defmodule Steinblick.Schedule do
  @moduledoc """
  When to check a source, from its venue's hours of operation: every minute
  while it's open, every 10 minutes in the hour before it opens and the hour
  after it closes, and not otherwise.

  It knows nothing of the site's rate limit: the poller runs each check at
  its scheduled time, or as soon after it as the site allows.
  """

  alias Steinblick.Source

  @margin_s 60 * 60
  @minute_us 60 * 1_000_000
  @mark_us 10 * 60 * 1_000_000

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
