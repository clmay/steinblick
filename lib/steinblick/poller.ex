defmodule Steinblick.Poller do
  @moduledoc """
  Polls one source, as politely as its robots.txt asks.

  Each poll archives what it found, and says how long to wait before the
  next one. Its state carries the site's robots.txt, which is reused for a
  day. Started as a process, it polls as soon as it starts, then again each
  time the wait is up.
  """

  use GenServer

  alias Steinblick.{Archive, HoursOfOperation, HTTP, RateLimit, Robots, Schedule}

  require Logger

  @agent "steinblick"
  @floor_ms 60_000
  @margin_interval_ms 10 * 60 * 1000
  @hours_max_age_s 24 * 60 * 60
  @robots_max_age_ms 24 * 60 * 60 * 1000

  # `read_hours_at` is set only during a poll that's due to read the venue's
  # hours of operation, as the time they're read.
  defstruct [:read_hours_at, :robots, :robots_fetched_at, :source]

  @type t() :: %__MODULE__{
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
  before opening or after closing, it's 10 minutes, but no later than the end
  of that hour, and never sooner than the crawl delay. While closed, it's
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
        {wait_ms, state}

      status ->
        state = %{state | read_hours_at: if(hours_due?(source, known, now), do: now)}
        {delay, state, outcome} = poll_open(state)
        {wait_after(outcome, delay, status), %{state | read_hours_at: nil}}
    end
  end

  # A poll that only fetched robots.txt comes back for the page as soon as the
  # crawl delay allows, whatever the hour.
  defp wait_after(:robots_fetched, delay, _status), do: delay
  defp wait_after(_outcome, delay, status), do: after_status(delay, status)

  defp poll_open(%__MODULE__{source: source} = state) do
    host = URI.parse(source.taplist_url()).host

    case RateLimit.claim(host, claim_delay(state)) do
      :ok ->
        {delay, state, outcome} = poll_claimed(state)
        hold_slot(host, delay)
        log_poll(source, outcome, delay)
        {delay, state, outcome}

      {:wait, wait_ms} ->
        {wait_ms, state, :held}

      {:error, exception} ->
        Logger.warning(
          "Not polling #{host}: can't claim its request slot: " <> Exception.message(exception)
        )

        {@floor_ms, state, :held}
    end
  end

  # In a margin, poll every 10 minutes, but come back when the margin ends (at
  # opening time, say), and never sooner than the delay the poll asked for.
  defp after_status(delay, :open), do: delay

  defp after_status(delay, {:margin, ms_left}),
    do: @margin_interval_ms |> min(ms_left) |> max(delay)

  # A source with hours of operation is polled around the hours it last read;
  # one without, or whose hours aren't known yet, at any hour.
  defp schedule(source, known, now) do
    if hours?(source) do
      hours = with {hours, _read_at} <- known, do: hours
      Schedule.status(hours, source.time_zone(), now)
    else
      :open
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

  # The wait is in whole milliseconds, so `now` plus the wait can fall just
  # short of the minute the next poll is due; show it to the nearest minute.
  defp log_closed(source, wait_ms, opens_at, now) do
    next_poll =
      now
      |> DateTime.add(wait_ms + 30_000, :millisecond)
      |> DateTime.shift_zone!(source.time_zone())

    Logger.info(
      "Not polling #{source.id()}: closed until #{clock(opens_at)}; " <>
        "next poll at #{clock(next_poll)} (in #{div(wait_ms, 3_600_000)}h " <>
        "#{wait_ms |> rem(3_600_000) |> div(60_000)}m)"
    )
  end

  defp clock(datetime), do: Calendar.strftime(datetime, "%-I:%M%P")

  defp hours?(source),
    do: Code.ensure_loaded?(source) and function_exported?(source, :hours_url, 0)

  defp hours_on_taplist?(source),
    do: hours?(source) and source.hours_url() == source.taplist_url()

  # Reads the hours from a page already fetched. If they can't be read, the
  # hours known before are kept, and the next poll tries again.
  defp remember_hours(source, html, read_at) do
    with {:ok, hours} <- source.parse_hours(html),
         :ok <- HoursOfOperation.record(source.id(), hours, read_at) do
      :ok
    else
      :error ->
        Logger.warning("Can't read #{source.id()}'s hours from #{source.hours_url()}")

      {:error, exception} ->
        Logger.warning("Can't record #{source.id()}'s hours: " <> Exception.message(exception))
    end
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
      {delay, check} = poll_page(state)
      {delay, state, check}
    else
      case fetch_robots(state) do
        {:ok, state} ->
          {delay(state.robots), state, :robots_fetched}

        {:error, reason} ->
          check = record_failure(state.source, {:robots_txt, reason})
          {wait(nil, reason), %{state | robots: nil, robots_fetched_at: nil}, check}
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

  defp archive_page(source, html) do
    case parse(source, html) do
      {:ok, []} -> record_failure(source, :no_taps, html)
      {:ok, taps} -> source.id() |> Archive.record_success(html, taps) |> unwrap!()
      {:error, message} -> record_failure(source, {:unparsable, message}, html)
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
        {:ok, html} -> {delay(robots), archive_fetched(source, html, read_hours_at)}
        {:error, reason} -> {wait(robots, reason), record_failure(source, reason)}
      end
    else
      {delay(robots), record_failure(source, :disallowed)}
    end
  end

  # Archives the taps first, so that hours can never get in their way.
  defp archive_fetched(source, html, read_hours_at) do
    check = archive_page(source, html)
    if read_hours_at && hours_on_taplist?(source), do: remember_hours(source, html, read_hours_at)
    check
  end

  defp log_poll(source, :robots_fetched, delay) do
    Logger.info("Polled #{source.id()}: robots.txt, next poll in #{div(delay, 1000)}s")
  end

  defp log_poll(source, %Archive.Check{result: result, error: error}, delay) do
    found = if error, do: "#{result} #{error}", else: "#{result}"

    Logger.info("Polled #{source.id()}: #{found}, next poll in #{div(delay, 1000)}s")
  end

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
