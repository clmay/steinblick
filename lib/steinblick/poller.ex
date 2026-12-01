defmodule Steinblick.Poller do
  @moduledoc """
  Polls one source, as politely as its robots.txt asks.

  Checks happen at the times the venue's hours set (see
  `Steinblick.Schedule`). Each check sends one request: the site's
  robots.txt, when the copy kept is over a day old, or else the tap list
  page. No request starts sooner after the last one's start than the site
  allows (see `Steinblick.RateLimit`): a check that can't send yet runs as
  soon as it may, and the schedule resumes after it. A check that fetched
  only robots.txt fetches the page as soon as the site allows.
  """

  use GenServer

  alias Steinblick.{Archive, HoursOfOperation, HTTP, RateLimit, Robots, Schedule, TapChanges}

  require Logger

  @agent "steinblick"
  @floor_ms 60_000
  @hours_max_age_s 24 * 60 * 60
  @robots_max_age_s 24 * 60 * 60
  @mark_ms 10 * 60 * 1000
  @max_redirects 5
  @permanent_redirects [301, 308]

  # `due` is the scheduled time of the check the poller is on, and `period`
  # the part of the venue's day last announced in the log. `url` is where the
  # tap list was last redirected to (`nil` for the source's own address),
  # `hops` how many redirects in a row led there, and `keep` whether every one
  # of them was permanent, so the address is kept once the check is done.
  defstruct [:due, :keep, :period, :robots, :robots_fetched_at, :source, :url, hops: 0]

  @type t() :: %__MODULE__{
          due: DateTime.t() | nil,
          hops: non_neg_integer(),
          keep: boolean() | nil,
          period: term(),
          robots: RobotsTxt.t() | nil,
          robots_fetched_at: DateTime.t() | nil,
          source: module(),
          url: String.t() | nil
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
  Returns how long the site asks us to leave between requests, in
  milliseconds.

  Follows the crawl delay the file sets for our agent, but never less than a
  minute.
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
  first check.
  """
  @spec new(module()) :: t()
  def new(source), do: %__MODULE__{source: source}

  @doc """
  Schedules the first check: the first the venue's hours set after `now`.
  Sends nothing.

  Returns when to run it, with the new state.
  """
  @spec first_check(t(), DateTime.t()) :: {DateTime.t(), t()}
  def first_check(%__MODULE__{source: source} = state, now \\ DateTime.utc_now()) do
    hours = hours(source)
    due = Schedule.next_check(hours, time_zone(source), now)

    with {:closed, opens_at} <- Schedule.period(hours, time_zone(source), now) do
      Logger.info(
        "Not polling #{source.id()}: closed until #{clock(opens_at)}; " <>
          "next poll #{next_poll(source, due, now)}"
      )
    end

    {due, %{state | due: due}}
  end

  @doc """
  Runs the check that's due, as of `now`, and archives what it found.

  Claims the site's request slot first, and sends nothing if it's still
  held or can't be claimed. Then sends one request: robots.txt, if the state
  has none from the last day, or else the tap list page, unless robots.txt
  disallows it, in which case it sends nothing. A robots.txt that can't be
  reached is archived as a failure, and so is a page with no taps, or one
  that won't parse, along with the page.

  Follows the tap list's redirects within the site at once, where robots.txt
  allows them; a page it disallows is skipped. A redirect to another site
  ends the check, and the next, at once, reads that site's robots.txt before
  the page. More than five redirects in a row fail. A permanent redirect (301
  or 308) is followed from then on; after a temporary one, the next check asks
  the address before it again.

  Returns when to run the next check, with the new state. That's the next
  time the venue's hours set (see `Steinblick.Schedule`), or later if the
  site's slot is held until then: for the crawl delay, at least a minute,
  from this request's start, or longer if the server asked for longer with
  `Retry-After`. A check that sent nothing, or fetched only robots.txt, runs
  again as soon as the site allows.
  """
  @spec check(t(), DateTime.t()) :: {DateTime.t(), t()}
  def check(%__MODULE__{source: source} = state, now \\ DateTime.utc_now()) do
    state = announce_period(state, hours(source))
    {outcome, earliest, state} = send_request(state, now)

    {next, state} =
      if done?(outcome) do
        due = Schedule.next_check(hours(source), time_zone(source), latest(now, state.due))
        {latest(due, earliest), %{state | due: due}}
      else
        {earliest, state}
      end

    log_check(state, outcome, next, now)
    {next, state}
  end

  # A check is done once it has fetched the tap list page, or found it can't.
  defp done?({:robots, _before, _robots}), do: false
  defp done?({:moved, _host}), do: false
  defp done?(:held), do: false
  defp done?({:claim_failed, _exception}), do: false
  defp done?(_outcome), do: true

  # Returns what came of the check, the earliest the next request may start
  # (`nil` if this check sent none), and the new state.
  defp send_request(%__MODULE__{source: source} = state, now) do
    host = host(state)

    if fresh?(state, now) and not allowed?(state) do
      record_failure(source, :disallowed)
      {{:page, :disallowed}, nil, state}
    else
      case RateLimit.claim(host, claim_delay(state, now), now) do
        :ok -> request(state, host, now)
        {:wait, wait_ms} -> {:held, after_ms(now, wait_ms), state}
        {:error, exception} -> {{:claim_failed, exception}, after_ms(now, @floor_ms), state}
      end
    end
  end

  # The slot is held for as long as the response asks before anything is
  # archived, so a crash while archiving can't make the next request sooner.
  defp request(%__MODULE__{source: source} = state, host, now) do
    if fresh?(state, now) do
      read_hours_at = if hours_due?(source, now), do: now

      case follow(state, url(state)) do
        {{:ok, html}, state} ->
          earliest = hold_slot(host, now, delay(state.robots))
          {{:page, archive_fetched(source, html, read_hours_at)}, earliest, settle(state)}

        {{:moved, new_host}, state} ->
          hold_slot(host, now, delay(state.robots))
          {{:moved, new_host}, now, %{state | robots: nil, robots_fetched_at: nil}}

        {:disallowed, state} ->
          earliest = hold_slot(host, now, delay(state.robots))
          record_failure(source, :disallowed)
          {{:page, :disallowed}, earliest, settle(state)}

        {{:error, reason}, state} ->
          earliest = hold_slot(host, now, wait(state.robots, reason))
          record_failure(source, reason)
          {{:page, {:failed, reason}}, earliest, settle(state)}
      end
    else
      case Robots.fetch(url(state)) do
        {:ok, robots} ->
          remember_delay(host, robots)
          earliest = hold_slot(host, now, delay(robots))

          {{:robots, state.robots, robots}, earliest,
           %{state | robots: robots, robots_fetched_at: now}}

        {:error, reason} ->
          earliest = hold_slot(host, now, wait(nil, reason))
          record_failure(source, {:robots_txt, reason})
          {{:robots_failed, reason}, earliest, %{state | robots: nil, robots_fetched_at: nil}}
      end
    end
  end

  # Fetches the tap list at `url`, following redirects within the site at
  # once, where robots.txt allows them. A redirect to another site ends the
  # check, so that site's robots.txt can be read first. More than five in a
  # row, counting those to other sites, fail.
  defp follow(%__MODULE__{source: source} = state, url) do
    case HTTP.get(url) do
      {:redirect, status, to} ->
        Logger.info("#{source.id()}'s tap list moved: #{url} → #{to}")

        state = %{
          state
          | hops: state.hops + 1,
            keep: state.keep != false and status in @permanent_redirects,
            url: to
        }

        cond do
          state.hops > @max_redirects -> {{:error, :too_many_redirects}, state}
          host_of(to) != host_of(url) -> {{:moved, host_of(to)}, state}
          not Robots.allowed?(state.robots, @agent, to) -> {:disallowed, state}
          true -> follow(state, to)
        end

      response ->
        {response, state}
    end
  end

  # Once a check is done: the redirects in a row start over, and the address
  # they led to is kept only if every one was permanent.
  defp settle(%__MODULE__{keep: false} = state), do: %{state | hops: 0, keep: nil, url: nil}
  defp settle(state), do: %{state | hops: 0, keep: nil}

  defp url(%__MODULE__{url: nil, source: source}), do: source.taplist_url()
  defp url(%__MODULE__{url: url}), do: url

  # Says when the venue enters another part of its day, as of the check's
  # scheduled time.
  defp announce_period(%__MODULE__{source: source} = state, hours) do
    case period_news(Schedule.period(hours, time_zone(source), state.due), state) do
      nil ->
        %{state | period: nil}

      {key, _message} when key == state.period ->
        state

      {key, message} ->
        Logger.info("#{source.id()} #{message}")
        %{state | period: key}
    end
  end

  # A part of the venue's day to announce, as a key that tells it from any
  # other, and what to say of it; `nil` for one whose own lines say enough.
  defp period_news({:open, nil}, _state), do: nil
  defp period_news({:closed, _opens_at}, _state), do: nil

  defp period_news({:open, closes_at}, state) do
    every = known_delay(state)

    {{:open, closes_at, every},
     "is open until #{clock(closes_at)}; polling every #{duration(every)}"}
  end

  defp period_news({:before_opening, opens_at}, state) do
    every = max(@mark_ms, known_delay(state))

    {{:before_opening, opens_at, every},
     "opens at #{clock(opens_at)}; polling every #{duration(every)} until then"}
  end

  defp period_news({:after_closing, closed_at, ends_at}, state) do
    every = max(@mark_ms, known_delay(state))

    {{:after_closing, closed_at, every},
     "closed at #{clock(closed_at)}; polling every #{duration(every)} until #{clock(ends_at)}"}
  end

  defp known_delay(%__MODULE__{robots: nil}), do: @floor_ms
  defp known_delay(%__MODULE__{robots: robots}), do: delay(robots)

  # A source with hours of operation is checked around the hours it last read;
  # one without, or whose hours aren't known yet, at any hour.
  defp hours(source) do
    with true <- hours?(source),
         {hours, _read_at} <- known_hours(source.id()) do
      hours
    else
      _none -> nil
    end
  end

  # Hours are read again once a day, however often the page they're on is
  # fetched, and on the first check that can if none are known.
  defp hours_due?(source, now) do
    hours?(source) and
      case known_hours(source.id()) do
        nil -> true
        {_hours, read_at} -> DateTime.diff(now, read_at) >= @hours_max_age_s
      end
  end

  defp clock(datetime), do: Calendar.strftime(datetime, "%-I:%M%P")

  defp hours?(source),
    do: Code.ensure_loaded?(source) and function_exported?(source, :hours_url, 0)

  defp hours_on_taplist?(source),
    do: hours?(source) and source.hours_url() == source.taplist_url()

  defp time_zone(source) do
    if Code.ensure_loaded?(source) and function_exported?(source, :time_zone, 0),
      do: source.time_zone(),
      else: "Etc/UTC"
  end

  defp host(%__MODULE__{} = state), do: host_of(url(state))
  defp host_of(url), do: URI.parse(url).host

  # Reads the hours from a page already fetched, and logs them if they
  # changed. If they can't be read, the hours known before are kept, and the
  # next check tries again.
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

  @impl GenServer
  def init(source), do: {:ok, %{poller: new(source), timer: nil}, {:continue, :start}}

  @impl GenServer
  def handle_continue(:start, %{poller: poller}) do
    {at, poller} = first_check(poller)
    {:noreply, %{poller: poller, timer: schedule(at)}}
  end

  @impl GenServer
  def handle_info(:check, %{poller: poller, timer: timer}) do
    if timer, do: Process.cancel_timer(timer)
    {at, poller} = check(poller)
    {:noreply, %{poller: poller, timer: schedule(at)}}
  end

  # Rounds up to the millisecond, so the timer never fires before `at`.
  defp schedule(at) do
    us = DateTime.diff(at, DateTime.utc_now(), :microsecond)
    Process.send_after(self(), :check, max(div(us + 999, 1000), 0))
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

  # The delay we know of before sending: the crawl delay, if robots.txt is
  # still fresh, or else the floor until it's been fetched again.
  defp claim_delay(state, now),
    do: if(fresh?(state, now), do: delay(state.robots), else: @floor_ms)

  defp fresh?(%__MODULE__{robots: nil}, _now), do: false

  defp fresh?(%__MODULE__{robots_fetched_at: fetched_at}, now),
    do: DateTime.diff(now, fetched_at) < @robots_max_age_s

  defp allowed?(%__MODULE__{robots: robots} = state),
    do: Robots.allowed?(robots, @agent, url(state))

  # Stores the crawl delay, so every later claim (after a restart, say) holds
  # the slot as long as the site asks.
  defp remember_delay(host, robots) do
    with {:error, exception} <- RateLimit.set_delay(host, delay(robots)) do
      Logger.warning("Can't record #{host}'s crawl delay: " <> Exception.message(exception))
    end
  end

  # Holds the site's slot until `ms` after the request's start, and returns
  # that time.
  defp hold_slot(host, started, ms) do
    until = after_ms(started, ms)

    with {:error, exception} <- RateLimit.hold(host, until) do
      Logger.warning("Can't hold #{host}'s request slot: " <> Exception.message(exception))
    end

    until
  end

  defp after_ms(datetime, ms), do: DateTime.add(datetime, ms, :millisecond)

  defp latest(a, nil), do: a
  defp latest(nil, b), do: b
  defp latest(a, b), do: if(DateTime.after?(a, b), do: a, else: b)

  defp parse(source, html) do
    {:ok, source.parse(html)}
  rescue
    exception -> {:error, Exception.message(exception)}
  end

  # Archives the taps first, so that hours can never get in their way.
  defp archive_fetched(source, html, read_hours_at) do
    result = archive_page(source, html)
    if read_hours_at && hours_on_taplist?(source), do: remember_hours(source, html, read_hours_at)
    result
  end

  # One line per check: the request it sent and what came of it, or why it
  # sent none, then when the next check is.
  # A move to another site polls there at once, so its line says only that.
  defp log_check(%__MODULE__{source: source}, {:moved, host}, _next, _now),
    do: Logger.info("Not polling #{source.id()}: moved to #{host}; polling new location now")

  defp log_check(%__MODULE__{source: source} = state, outcome, next, now) do
    {level, message} = check_message(outcome, source, host(state), url(state))

    Logger.log(
      level,
      "#{message}; #{closing(state, outcome, now)}" <>
        "next poll#{of(outcome, source)} #{next_poll(source, next, now)}"
    )

    with {:page, {:changed, lines}} <- outcome,
         do: Enum.each(lines, &Logger.info("  " <> &1))
  end

  # A check that's done, as the venue closes, says how long it'll be closed.
  defp closing(%__MODULE__{source: source}, outcome, now) do
    with true <- done?(outcome),
         {:closed, opens_at} <-
           Schedule.period(hours(source), time_zone(source), DateTime.add(now, 1)) do
      "closed until #{clock(opens_at)}; "
    else
      _open -> ""
    end
  end

  # A line about a request names the source the next poll is of; a line that
  # begins "Not polling <source>" already has.
  defp of(:held, _source), do: ""
  defp of({:claim_failed, _exception}, _source), do: ""
  defp of(_outcome, source), do: " of #{source.id()}"

  defp check_message({:robots, before, robots}, _source, host, url),
    do: {:info, "Fetched #{host}/robots.txt: #{robots_news(url, before, robots)}"}

  defp check_message({:robots_failed, reason}, _source, host, _url),
    do: {:warning, "Couldn't fetch #{host}/robots.txt: #{describe(reason)}"}

  defp check_message({:page, {:changed, []}}, source, _host, _url),
    do: {:info, "Fetched #{source.id()}'s tap list: changed"}

  defp check_message({:page, {:changed, lines}}, source, _host, _url),
    do: {:info, "Fetched #{source.id()}'s tap list: #{count(lines, "change")}"}

  defp check_message({:page, :unchanged}, source, _host, _url),
    do: {:info, "Fetched #{source.id()}'s tap list: unchanged"}

  defp check_message({:page, :no_taps}, source, _host, _url),
    do: {:warning, "Fetched #{source.id()}'s tap list: no taps found (page kept)"}

  defp check_message({:page, {:unparsable, message}}, source, _host, _url),
    do: {:warning, "Fetched #{source.id()}'s tap list: couldn't parse (page kept): #{message}"}

  defp check_message({:page, {:failed, reason}}, source, _host, _url),
    do: {:warning, "Couldn't fetch #{source.id()}'s tap list: #{describe(reason)}"}

  defp check_message({:page, :disallowed}, source, _host, _url),
    do: {:warning, "Skipped #{source.id()}'s tap list: disallowed by robots.txt"}

  defp check_message(:held, source, host, _url),
    do: {:info, "Not polling #{source.id()}: #{host}'s request slot is held"}

  defp check_message({:claim_failed, exception}, source, host, _url) do
    {:warning,
     "Not polling #{source.id()}: can't claim #{host}'s request slot: " <>
       Exception.message(exception)}
  end

  defp count([_one], noun), do: "1 #{noun}"
  defp count(list, noun), do: "#{length(list)} #{noun}s"

  # What robots.txt says for the tap list: all of it on first reading it, and
  # after that only what changed.
  defp robots_news(url, nil, robots),
    do: "crawl delay #{seconds(delay(robots))}, tap list #{allowance(url, robots)}"

  defp robots_news(url, before, robots) do
    news =
      [
        delay(before) != delay(robots) &&
          "crawl delay #{seconds(delay(before))} → #{seconds(delay(robots))}",
        allowance(url, before) != allowance(url, robots) &&
          "tap list #{allowance(url, before)} → #{allowance(url, robots)}"
      ]
      |> Enum.filter(& &1)

    if news == [], do: "unchanged", else: Enum.join(news, "; ")
  end

  defp allowance(url, robots) do
    if Robots.allowed?(robots, @agent, url),
      do: "allowed",
      else: "disallowed"
  end

  defp describe(:too_many_redirects), do: "more than #{@max_redirects} redirects"
  defp describe({:status, status, nil}), do: "status #{status}"

  defp describe({:status, status, retry_after}),
    do: "status #{status}, Retry-After #{retry_after}s"

  defp describe(%{__exception__: true} = exception), do: Exception.message(exception)
  defp describe(reason), do: inspect(reason)

  defp next_poll(source, next, now) do
    at = DateTime.shift_zone!(next, time_zone(source))
    "at #{clock(at)} (in #{duration(DateTime.diff(next, now, :millisecond))})"
  end

  # To the nearest second under a minute, and the nearest minute from there.
  defp duration(ms) when ms < 59_500, do: "#{round(ms / 1000)}s"

  defp duration(ms) do
    minutes = round(ms / 60_000)

    case {div(minutes, 1440), div(rem(minutes, 1440), 60), rem(minutes, 60)} do
      {0, 0, m} -> "#{m}m"
      {0, h, 0} -> "#{h}h"
      {0, h, m} -> "#{h}h #{m}m"
      {d, 0, _m} -> "#{d}d"
      {d, h, _m} -> "#{d}d #{h}h"
    end
  end

  defp seconds(ms) when rem(ms, 1000) == 0, do: "#{div(ms, 1000)}s"
  defp seconds(ms), do: "#{ms / 1000}s"

  defp record_failure(source, reason, html \\ nil) do
    source.id() |> Archive.record_failure(reason, html) |> unwrap!()
  end

  # If archiving fails, crash: the slot was claimed and held first, so the
  # restarted poller can't send the site anything sooner.
  defp unwrap!({:ok, check}), do: check

  defp wait(robots, reason) do
    base = if robots, do: delay(robots), else: @floor_ms

    case reason do
      {:status, _status, seconds} when is_integer(seconds) -> max(seconds * 1000, base)
      _ -> base
    end
  end
end
