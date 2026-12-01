defmodule Steinblick.Poller do
  @moduledoc """
  Polls one source, as politely as its robots.txt asks.

  Each poll archives what it found, and says how long to wait before the
  next one. Its state carries the site's robots.txt, which is reused for a
  day. Started as a process, it polls as soon as it starts, then again each
  time the wait is up.
  """

  use GenServer

  alias Steinblick.{Archive, HoursOfOperation, HTTP, RateLimit, Robots, Schedule, TapChanges}

  require Logger

  @agent "steinblick"
  @floor_ms 60_000
  @hours_max_age_s 24 * 60 * 60
  @robots_max_age_ms 24 * 60 * 60 * 1000

  # `period` is the part of the venue's day last announced in the log.
  # `read_hours_at` is set only during a poll that's due to read the venue's
  # hours of operation, as the time they're read.
  defstruct [:period, :read_hours_at, :robots, :robots_fetched_at, :source]

  @type t() :: %__MODULE__{
          period: term(),
          read_hours_at: DateTime.t() | nil,
          robots: RobotsTxt.t() | nil,
          robots_fetched_at: integer() | nil,
          source: module()
        }

  @doc """
  Returns a child spec for polling `source`, with an id of its own, so one
  supervisor can run a poller for every source.
  """
  @spec child_spec(module()) :: Supervisor.child_spec()
  def child_spec(source) do
    %{id: {__MODULE__, source}, start: {__MODULE__, :start_link, [source]}}
  end

  @doc """
  Starts a process that polls `source`, a `Steinblick.Source`, until it's
  stopped.

  Refuses a source whose hours of operation are on a page other than its tap
  list page, returning `{:error, {:hours_page_unsupported, source}}`: reading
  hours from a page of their own isn't built yet, and without it the source
  would be polled at any hour.
  """
  @spec start_link(module()) :: GenServer.on_start()
  def start_link(source) do
    if hours?(source) and not hours_on_taplist?(source) do
      {:error, {:hours_page_unsupported, source}}
    else
      GenServer.start_link(__MODULE__, source)
    end
  end

  @doc """
  Returns how long to wait between polls, in milliseconds.

  Follows the crawl delay the file sets for our agent, but never polls
  more often than once a minute.
  """
  @spec delay(RobotsTxt.t()) :: pos_integer()
  def delay(robots) do
    case RobotsTxt.crawl_delay(robots, @agent) do
      nil -> @floor_ms
      seconds -> (seconds * 1000) |> round() |> max(@floor_ms)
    end
  end

  @doc """
  Returns the state for polling `source`, a `Steinblick.Source`, before its
  first poll.
  """
  @spec new(module()) :: t()
  def new(source), do: %__MODULE__{source: source}

  @doc """
  Polls the source once, as of `now`, and archives what it found.

  If the source has hours of operation (see `Steinblick.Schedule`) and the
  venue is closed at `now`, sends nothing and records nothing. Otherwise first
  claims the site's request slot (see `Steinblick.RateLimit`), and sends
  nothing if the slot is still held or can't be claimed. Then sends one
  request: robots.txt, if the state has none from the last day, or else the
  tap page, which it skips if robots.txt disallows it. A robots.txt that
  can't be reached is archived as a failure, and so is a page with no taps,
  or one that won't parse, along with the page.

  Returns how many milliseconds to wait before the next poll, with the new
  state. While the venue is open, that's the crawl delay (at least a minute),
  or longer if the server asked for longer with `Retry-After`. In the hour
  before opening or after closing, it's until that hour's next 10-minute mark
  (see `Steinblick.Schedule`), but never sooner than that delay. If the venue
  will be closed by then, as after the last mark, an hour after closing, it's
  until the next of those hours begins. While closed, it's
  until the next of those hours begins. After fetching robots.txt alone, it's
  the crawl delay, whatever the hour, so the page follows as soon as it may.
  The site's slot is held for the crawl delay too, so not even a restart can
  poll sooner.
  """
  @spec poll(t(), DateTime.t()) :: {pos_integer(), t()}
  def poll(%__MODULE__{source: source} = state, now \\ DateTime.utc_now()) do
    known = if hours?(source), do: known_hours(source.id())

    case schedule(source, known, now) do
      {:closed, wait_ms, opens_at} ->
        log_closed(source, wait_ms, opens_at, now)
        {wait_ms, %{state | period: nil}}

      status ->
        state = %{state | read_hours_at: if(hours_due?(source, known, now), do: now)}
        {delay, state, outcome} = poll_open(state)
        {wait, closed_until} = outcome |> wait_after(delay, status) |> past_closed(source, now)
        state = announce_period(state, status)
        log_poll(source, outcome, closed_until, wait, now)
        {wait, %{state | read_hours_at: nil}}
    end
  end

  # A poll that only fetched robots.txt comes back for the page as soon as the
  # crawl delay allows, whatever the hour.
  defp wait_after({:robots, _before, _robots}, delay, _status), do: delay
  defp wait_after(_outcome, delay, status), do: after_status(delay, status)

  # If the venue will be closed by the time the next poll is due, there's
  # nothing to wake for until the next margin begins: waits until then
  # instead, and returns when the venue next opens, for the log to say so.
  defp past_closed(wait, source, now) do
    known = if hours?(source), do: known_hours(source.id())

    case schedule(source, known, DateTime.add(now, wait, :millisecond)) do
      {:closed, until_margin, opens_at} -> {wait + until_margin, opens_at}
      _status -> {wait, nil}
    end
  end

  # Says when the venue enters another part of its day, once robots.txt has
  # been read, so the interval it gives is the one the site allows.
  defp announce_period(%__MODULE__{} = state, status) do
    if fresh?(state) do
      case period(status, delay(state.robots)) do
        nil ->
          %{state | period: nil}

        {key, _message} when key == state.period ->
          state

        {key, message} ->
          Logger.info("#{state.source.id()} #{message}")
          %{state | period: key}
      end
    else
      state
    end
  end

  # A part of the venue's day to announce, as a key that tells it from any
  # other, and what to say of it; `nil` for one whose own lines say enough.
  defp period({:open, nil}, _delay), do: nil

  defp period({:open, closes_at}, delay) do
    {{:open, closes_at, delay},
     "is open until #{clock(closes_at)}; polling every #{duration(delay)}"}
  end

  defp period({:before_opening, _until_mark, opens_at}, delay) do
    every = max(Schedule.mark_ms(), delay)

    {{:before_opening, opens_at, every},
     "opens at #{clock(opens_at)}; polling every #{duration(every)} until then"}
  end

  defp period({:after_closing, _until_mark, closed_at, until}, delay) do
    every = max(Schedule.mark_ms(), delay)

    {{:after_closing, closed_at, every},
     "closed at #{clock(closed_at)}; polling every #{duration(every)} until #{clock(until)}"}
  end

  defp period({:last, _until_margin, _opens_at}, _delay), do: nil

  defp poll_open(%__MODULE__{source: source} = state) do
    host = URI.parse(source.taplist_url()).host

    case RateLimit.claim(host, claim_delay(state)) do
      :ok ->
        {delay, state, outcome} = poll_claimed(state)
        hold_slot(host, delay)
        {delay, state, outcome}

      {:wait, wait_ms} ->
        {wait_ms, state, :held}

      {:error, exception} ->
        {@floor_ms, state, {:claim_failed, exception}}
    end
  end

  # In a margin, poll on its next 10-minute mark, but never sooner than the
  # delay the poll asked for. The last mark has no mark after it.
  defp after_status(delay, {:open, _closes_at}), do: delay
  defp after_status(delay, {:before_opening, until_mark, _opens_at}), do: max(until_mark, delay)

  defp after_status(delay, {:after_closing, until_mark, _closed_at, _until}),
    do: max(until_mark, delay)

  defp after_status(delay, {:last, _until_margin, _opens_at}), do: delay

  # A source with hours of operation is polled around the hours it last read;
  # one without, or whose hours aren't known yet, at any hour.
  defp schedule(source, known, now) do
    if hours?(source) do
      hours = with {hours, _read_at} <- known, do: hours
      Schedule.status(hours, source.time_zone(), now)
    else
      {:open, nil}
    end
  end

  # Hours are read again once a day, however often the page they're on is
  # fetched, and on the first poll that can if none are known.
  defp hours_due?(source, known, now) do
    hours?(source) and
      case known do
        nil -> true
        {_hours, read_at} -> DateTime.diff(now, read_at) >= @hours_max_age_s
      end
  end

  defp log_closed(source, wait_ms, opens_at, now) do
    Logger.info(
      "Not polling #{source.id()}: closed until #{clock(opens_at)}; " <>
        "next poll #{next_poll(source, wait_ms, now)}"
    )
  end

  defp clock(datetime), do: Calendar.strftime(datetime, "%-I:%M%P")

  defp hours?(source),
    do: Code.ensure_loaded?(source) and function_exported?(source, :hours_url, 0)

  defp hours_on_taplist?(source),
    do: hours?(source) and source.hours_url() == source.taplist_url()

  # Reads the hours from a page already fetched, and logs them if they
  # changed. If they can't be read, the hours known before are kept, and the
  # next poll tries again.
  defp remember_hours(source, html, read_at) do
    with {:ok, hours} <- source.parse_hours(html),
         before = known_hours(source.id()),
         :ok <- HoursOfOperation.record(source.id(), hours, read_at) do
      log_hours(source, before, hours)
    else
      :error ->
        Logger.warning("Can't read #{source.id()}'s hours from #{source.hours_url()}")

      {:error, exception} ->
        Logger.warning("Can't record #{source.id()}'s hours: " <> Exception.message(exception))
    end
  end

  defp log_hours(source, nil, hours),
    do: Logger.info("Read #{source.id()}'s hours: #{HoursOfOperation.describe(hours)}")

  defp log_hours(source, {before, _read_at}, hours) do
    with news when is_binary(news) <- HoursOfOperation.describe_changes(before, hours),
         do: Logger.info("Read #{source.id()}'s hours: #{news}")
  end

  defp known_hours(source_id) do
    case HoursOfOperation.latest(source_id) do
      {:ok, hours, read_at} ->
        {hours, read_at}

      :none ->
        nil

      {:error, exception} ->
        Logger.warning("Can't read #{source_id}'s hours: " <> Exception.message(exception))
        nil
    end
  end

  # Each poll sends one request: robots.txt when it's due, or else the page.
  defp poll_claimed(state) do
    if fresh?(state) do
      {delay, result} = poll_page(state)
      {delay, state, {:page, result}}
    else
      case fetch_robots(state) do
        {:ok, new_state} ->
          {delay(new_state.robots), new_state, {:robots, state.robots, new_state.robots}}

        {:error, reason} ->
          record_failure(state.source, {:robots_txt, reason})

          {wait(nil, reason), %{state | robots: nil, robots_fetched_at: nil},
           {:robots_failed, reason}}
      end
    end
  end

  @impl GenServer
  def init(source), do: {:ok, %{poller: new(source), timer: nil}, {:continue, :poll}}

  @impl GenServer
  def handle_continue(:poll, state), do: {:noreply, poll_and_schedule(state)}

  @impl GenServer
  def handle_info(:poll, state), do: {:noreply, poll_and_schedule(state)}

  # Cancels any poll still pending, so only one is ever scheduled.
  defp poll_and_schedule(%{poller: poller, timer: timer}) do
    if timer, do: Process.cancel_timer(timer)
    {delay, poller} = poll(poller)

    %{poller: poller, timer: Process.send_after(self(), :poll, delay)}
  end

  # Archives the page, and returns what came of it: `{:changed, lines}` (one
  # line per tap that changed), `:unchanged`, or why it couldn't be used.
  defp archive_page(source, html) do
    case parse(source, html) do
      {:ok, []} ->
        record_failure(source, :no_taps, html)
        :no_taps

      {:ok, taps} ->
        before = Archive.latest_taps(source.id())

        case source.id() |> Archive.record_success(html, taps) |> unwrap!() do
          %Archive.Check{result: :changed} ->
            {:changed, TapChanges.describe(source, before, taps)}

          %Archive.Check{result: :unchanged} ->
            :unchanged
        end

      {:error, message} ->
        record_failure(source, {:unparsable, message}, html)
        {:unparsable, message}
    end
  end

  # The delay we know of before polling: the crawl delay, if robots.txt is
  # still fresh, or else the floor until it's been fetched again.
  defp claim_delay(state), do: if(fresh?(state), do: delay(state.robots), else: @floor_ms)

  defp fresh?(%__MODULE__{robots: nil}), do: false

  defp fresh?(%__MODULE__{robots_fetched_at: fetched_at}),
    do: now() - fetched_at < @robots_max_age_ms

  # Stores the crawl delay before the page is fetched, so even if this poll
  # crashes, the next one (after a restart, say) waits as long as the site asks.
  defp remember_delay(source, robots) do
    host = URI.parse(source.taplist_url()).host

    with {:error, exception} <- RateLimit.set_delay(host, delay(robots)) do
      Logger.warning("Can't record #{host}'s crawl delay: " <> Exception.message(exception))
    end
  end

  defp hold_slot(host, delay) do
    with {:error, exception} <- RateLimit.defer(host, delay) do
      Logger.warning("Can't hold #{host}'s request slot: " <> Exception.message(exception))
    end
  end

  defp now, do: System.monotonic_time(:millisecond)

  defp parse(source, html) do
    {:ok, source.parse(html)}
  rescue
    exception -> {:error, Exception.message(exception)}
  end

  defp poll_page(%__MODULE__{read_hours_at: read_hours_at, robots: robots, source: source}) do
    url = source.taplist_url()

    if RobotsTxt.allowed?(robots, @agent, url) do
      case HTTP.get(url) do
        {:ok, html} ->
          {delay(robots), archive_fetched(source, html, read_hours_at)}

        {:error, reason} ->
          record_failure(source, reason)
          {wait(robots, reason), {:failed, reason}}
      end
    else
      record_failure(source, :disallowed)
      {delay(robots), :disallowed}
    end
  end

  # Archives the taps first, so that hours can never get in their way.
  defp archive_fetched(source, html, read_hours_at) do
    result = archive_page(source, html)
    if read_hours_at && hours_on_taplist?(source), do: remember_hours(source, html, read_hours_at)
    result
  end

  # One line per poll: the request it sent and what came of it, or why it sent
  # none, then when the next poll is, once every rule has set the wait.
  defp log_poll(source, outcome, closed_until, wait, now) do
    {level, message} = poll_message(outcome, source, URI.parse(source.taplist_url()).host)

    Logger.log(
      level,
      "#{message}; #{closing(closed_until)}" <>
        "next poll#{of(outcome, source)} #{next_poll(source, wait, now)}"
    )

    with {:page, {:changed, lines}} <- outcome,
         do: Enum.each(lines, &Logger.info("  " <> &1))
  end

  # When the next poll waits for the next margin, the venue is closed until
  # it next opens.
  defp closing(nil), do: ""
  defp closing(opens_at), do: "closed until #{clock(opens_at)}; "

  # A line about a request names the source the next poll is of; a line that
  # begins "Not polling <source>" already has.
  defp of(:held, _source), do: ""
  defp of({:claim_failed, _exception}, _source), do: ""
  defp of(_outcome, source), do: " of #{source.id()}"

  defp poll_message({:robots, before, robots}, source, host),
    do: {:info, "Fetched #{host}/robots.txt: #{robots_news(source, before, robots)}"}

  defp poll_message({:robots_failed, reason}, _source, host),
    do: {:warning, "Couldn't fetch #{host}/robots.txt: #{describe(reason)}"}

  defp poll_message({:page, {:changed, []}}, source, _host),
    do: {:info, "Fetched #{source.id()}'s tap list: changed"}

  defp poll_message({:page, {:changed, lines}}, source, _host),
    do: {:info, "Fetched #{source.id()}'s tap list: #{count(lines, "change")}"}

  defp poll_message({:page, :unchanged}, source, _host),
    do: {:info, "Fetched #{source.id()}'s tap list: unchanged"}

  defp poll_message({:page, :no_taps}, source, _host),
    do: {:warning, "Fetched #{source.id()}'s tap list: no taps found (page kept)"}

  defp poll_message({:page, {:unparsable, message}}, source, _host),
    do: {:warning, "Fetched #{source.id()}'s tap list: couldn't parse (page kept): #{message}"}

  defp poll_message({:page, {:failed, reason}}, source, _host),
    do: {:warning, "Couldn't fetch #{source.id()}'s tap list: #{describe(reason)}"}

  defp poll_message({:page, :disallowed}, source, _host),
    do: {:warning, "Skipped #{source.id()}'s tap list: disallowed by robots.txt"}

  defp poll_message(:held, source, host),
    do: {:info, "Not polling #{source.id()}: #{host}'s request slot is held"}

  defp poll_message({:claim_failed, exception}, source, host) do
    {:warning,
     "Not polling #{source.id()}: can't claim #{host}'s request slot: " <>
       Exception.message(exception)}
  end

  defp count([_one], noun), do: "1 #{noun}"
  defp count(list, noun), do: "#{length(list)} #{noun}s"

  # What robots.txt says for the tap list: all of it on first reading it, and
  # after that only what changed.
  defp robots_news(source, nil, robots),
    do: "crawl delay #{seconds(delay(robots))}, tap list #{allowance(source, robots)}"

  defp robots_news(source, before, robots) do
    news =
      [
        delay(before) != delay(robots) &&
          "crawl delay changed from #{seconds(delay(before))} to #{seconds(delay(robots))}",
        allowance(source, before) != allowance(source, robots) &&
          "tap list now #{allowance(source, robots)}"
      ]
      |> Enum.filter(& &1)

    if news == [], do: "unchanged", else: Enum.join(news, ", ")
  end

  defp allowance(source, robots) do
    if RobotsTxt.allowed?(robots, @agent, source.taplist_url()),
      do: "allowed",
      else: "disallowed"
  end

  defp describe({:status, status, nil}), do: "status #{status}"

  defp describe({:status, status, retry_after}),
    do: "status #{status}, Retry-After #{retry_after}s"

  defp describe(%{__exception__: true} = exception), do: Exception.message(exception)
  defp describe(reason), do: inspect(reason)

  # The wait is in whole milliseconds, so `now` plus the wait can fall just
  # short of the minute the next poll is due; show it to the nearest minute.
  defp next_poll(source, wait, now) do
    at =
      now
      |> DateTime.add(wait + 30_000, :millisecond)
      |> DateTime.shift_zone!(time_zone(source))

    "at #{clock(at)} (in #{duration(wait)})"
  end

  defp time_zone(source) do
    if function_exported?(source, :time_zone, 0), do: source.time_zone(), else: "Etc/UTC"
  end

  # To the nearest second under a minute, and the nearest minute from there.
  defp duration(ms) when ms < 59_500, do: "#{round(ms / 1000)}s"

  defp duration(ms) do
    minutes = round(ms / 60_000)

    case {div(minutes, 60), rem(minutes, 60)} do
      {0, m} -> "#{m}m"
      {h, 0} -> "#{h}h"
      {h, m} -> "#{h}h #{m}m"
    end
  end

  defp seconds(ms) when rem(ms, 1000) == 0, do: "#{div(ms, 1000)}s"
  defp seconds(ms), do: "#{ms / 1000}s"

  defp record_failure(source, reason, html \\ nil) do
    source.id() |> Archive.record_failure(reason, html) |> unwrap!()
  end

  # If archiving fails, crash: the slot was claimed first, so the restarted
  # poller can't poll the site any sooner.
  defp unwrap!({:ok, check}), do: check

  defp wait(robots, reason) do
    base = if robots, do: delay(robots), else: @floor_ms

    case reason do
      {:status, _status, seconds} when is_integer(seconds) -> max(seconds * 1000, base)
      _ -> base
    end
  end

  defp fetch_robots(%__MODULE__{} = state) do
    with {:ok, robots} <- Robots.fetch(state.source.taplist_url()) do
      remember_delay(state.source, robots)
      {:ok, %{state | robots: robots, robots_fetched_at: now()}}
    end
  end
end
