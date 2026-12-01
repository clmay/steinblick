defmodule Steinblick.Schedule do
  @moduledoc """
  Decides when a source may be polled, from its venue's hours of operation:
  while it's open, in the margins of an hour before it opens and an hour after
  it closes, and not otherwise.
  """

  alias Steinblick.Source

  @margin_s 60 * 60
  @mark_ms 10 * 60 * 1000
  @last_mark_grace_ms 60 * 1000
  @minute_us 60 * 1_000_000
  @mark_us 10 * 60 * 1_000_000

  @typedoc """
  Where `now` falls in the venue's day, with times in its local time:

    * `{:open, closes_at}`: open until `closes_at`, or at any hour (`nil`)
      when its hours aren't known
    * `{:before_opening, until_mark, opens_at}`: in the margin before it opens
    * `{:after_closing, until_mark, closed_at, until}`: in the margin after it
      closed, which ends at `until`
    * `{:last, until_margin, opens_at}`: on the last mark of the margin after
      closing
    * `{:closed, until_margin, opens_at}`: closed

  `until_mark` is the milliseconds until the margin's next 10-minute mark, and
  `until_margin` those until the next margin begins, an hour before the venue
  opens at `opens_at`.
  """
  @type status() ::
          {:open, DateTime.t() | nil}
          | {:before_opening, non_neg_integer(), DateTime.t()}
          | {:after_closing, non_neg_integer(), DateTime.t(), DateTime.t()}
          | {:last, pos_integer(), DateTime.t()}
          | {:closed, pos_integer(), DateTime.t()}

  @doc """
  Returns the milliseconds between a margin's marks.
  """
  @spec mark_ms() :: pos_integer()
  def mark_ms, do: @mark_ms

  @doc """
  Returns where `now` falls for a venue with `hours`, in `time_zone`.

  It's open from opening time until closing time. It's in a margin from an
  hour before opening until opening time, and from closing time until an hour
  after. A margin is marked every 10 minutes from its start (an hour before
  opening, or closing time), which lands on its end too. Opening time is open;
  an hour after closing is the last mark, and holds for a minute after it,
  since a poll due then lands a little late. With no hours
  known (`nil`), or none listed (`%{}`), it's always open, so the source is
  polled at any hour and its hours can be read again.
  """
  @spec status(Source.hours() | nil, String.t(), DateTime.t()) :: status()
  def status(hours, _time_zone, _now) when hours == nil or map_size(hours) == 0,
    do: {:open, nil}

  def status(hours, time_zone, now) do
    windows = windows(hours, time_zone, now)

    cond do
      window =
          Enum.find(windows, fn w -> not before?(now, w.open) and before?(now, w.close) end) ->
        {:open, window.close}

      window =
          Enum.find(windows, fn w ->
            not before?(now, w.from) and before?(now, last_mark_until(w))
          end) ->
        margin(windows, window, now)

      true ->
        next = next_window(windows, now)
        {:closed, DateTime.diff(next.from, now, :millisecond), next.open}
    end
  end

  @doc """
  Returns the first scheduled check after `since`, for a venue with `hours`
  in `time_zone`.

  Checks are every 10 minutes in the hour before opening, from an hour before
  until opening; every minute while open, from opening time until closing
  time; and every 10 minutes in the hour after closing, from closing time
  until an hour after, both included. There are none otherwise. With no hours
  known (`nil`), or none listed (`%{}`), it's every minute, on the minute.

  Pass the time the last check was due, or started: a check that started late
  doesn't move the ones after it. The time comes back in UTC.
  """
  @spec next_check(Source.hours() | nil, String.t(), DateTime.t()) :: DateTime.t()
  def next_check(hours, _time_zone, since) when hours == nil or map_size(hours) == 0 do
    minute = %{since | second: 0, microsecond: {0, 0}}
    DateTime.add(minute, 60, :second)
  end

  def next_check(hours, time_zone, since) do
    hours
    |> windows(time_zone, since)
    |> Enum.flat_map(fn w ->
      [
        {w.from, @mark_us, w.open, :exclusive},
        {w.open, @minute_us, w.close, :exclusive},
        {w.close, @mark_us, w.to, :inclusive}
      ]
    end)
    |> Enum.flat_map(&next_in(&1, since))
    |> Enum.min(DateTime)
    |> DateTime.shift_zone!("Etc/UTC")
    |> DateTime.truncate(:second)
  end

  # The first check after `since` in a run of checks every `step` from `start`
  # until `finish`, if there's one.
  defp next_in({start, step, finish, ends}, since) do
    elapsed = DateTime.diff(since, start, :microsecond)
    count = if elapsed < 0, do: 0, else: div(elapsed, step) + 1
    check = DateTime.add(start, count * step, :microsecond)

    case DateTime.compare(check, finish) do
      :lt -> [check]
      :eq when ends == :inclusive -> [check]
      _later -> []
    end
  end

  @doc """
  Returns the part of the day `at` is in, for a venue with `hours` in
  `time_zone`, with times in its local time:

    * `{:before_opening, opens_at}`, in the hour before it opens
    * `{:open, closes_at}`, while it's open, or `{:open, nil}` at any hour
      when its hours aren't known
    * `{:after_closing, closed_at, ends_at}`, in the hour after it closed,
      both ends included
    * `{:closed, opens_at}`, otherwise

  Before opening wins over after closing when the venue reopens within an
  hour of closing.
  """
  @spec period(Source.hours() | nil, String.t(), DateTime.t()) ::
          {:before_opening, DateTime.t()}
          | {:open, DateTime.t() | nil}
          | {:after_closing, DateTime.t(), DateTime.t()}
          | {:closed, DateTime.t()}
  def period(hours, _time_zone, _at) when hours == nil or map_size(hours) == 0, do: {:open, nil}

  def period(hours, time_zone, at) do
    windows = windows(hours, time_zone, at)

    cond do
      w = Enum.find(windows, &(not before?(at, &1.open) and before?(at, &1.close))) ->
        {:open, w.close}

      w = Enum.find(windows, &(not before?(at, &1.from) and before?(at, &1.open))) ->
        {:before_opening, w.open}

      w = Enum.find(windows, &(not before?(at, &1.close) and not before?(&1.to, at))) ->
        {:after_closing, w.close, w.to}

      true ->
        {:closed, next_window(windows, at).open}
    end
  end

  # Yesterday's window can run past midnight into today, and since every
  # listed weekday comes around within a week, so does the next window.
  defp windows(hours, time_zone, now) do
    today = now |> DateTime.shift_zone!(time_zone) |> DateTime.to_date()

    for offset <- -1..7,
        date = Date.add(today, offset),
        {:ok, {open, close}} <- [Map.fetch(hours, Date.day_of_week(date))],
        do: window(date, open, close, time_zone)
  end

  # The margin's last mark, an hour after closing, holds for a minute after
  # it: a poll due then lands a little late, after the one before it took
  # its time to answer.
  defp last_mark_until(window), do: DateTime.add(window.to, @last_mark_grace_ms, :millisecond)

  defp margin(windows, window, now) do
    cond do
      before?(now, window.open) ->
        {:before_opening, until_next_mark(window.from, window.open, now), window.open}

      before?(now, window.to) ->
        {:after_closing, until_next_mark(window.close, window.to, now), window.close, window.to}

      true ->
        next = next_window(windows, now)
        {:last, DateTime.diff(next.from, now, :millisecond), next.open}
    end
  end

  # Marks fall every 10 minutes from the margin's start, and on its end. The
  # next is the first after `now`, or the end itself once `now` reaches it.
  defp until_next_mark(start, finish, now) do
    since_start = DateTime.diff(now, start, :millisecond)
    next = (div(since_start, @mark_ms) + 1) * @mark_ms - since_start
    min(next, DateTime.diff(finish, now, :millisecond))
  end

  defp next_window(windows, now) do
    windows
    |> Enum.filter(&before?(now, &1.from))
    |> Enum.min_by(& &1.from, DateTime)
  end

  defp before?(a, b), do: DateTime.compare(a, b) == :lt

  # A closing time at or before the opening time is after midnight.
  defp window(date, open, close, time_zone) do
    close_date = if Time.compare(close, open) == :gt, do: date, else: Date.add(date, 1)
    open_at = local(date, open, time_zone, :earliest)
    close_at = local(close_date, close, time_zone, :latest)

    %{
      from: DateTime.add(open_at, -@margin_s),
      open: open_at,
      close: close_at,
      to: DateTime.add(close_at, @margin_s)
    }
  end

  # Local times that happen twice (clocks back) or never (clocks forward)
  # resolve to whichever end keeps the venue open longest.
  defp local(date, time, time_zone, prefer) do
    case DateTime.new(date, time, time_zone) do
      {:ok, datetime} -> datetime
      {:ambiguous, first, second} -> if prefer == :earliest, do: first, else: second
      {:gap, before, just_after} -> if prefer == :earliest, do: before, else: just_after
    end
  end
end
