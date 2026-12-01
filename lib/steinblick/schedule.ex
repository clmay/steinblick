defmodule Steinblick.Schedule do
  @moduledoc """
  Decides when a source may be polled, from its venue's hours of operation:
  while it's open, in the margins of an hour before it opens and an hour after
  it closes, and not otherwise.
  """

  alias Steinblick.Source

  @margin_s 60 * 60
  @mark_ms 10 * 60 * 1000

  @typedoc """
  Where `now` falls: open, in a margin (with the milliseconds until its next
  10-minute mark), or closed (with the milliseconds until the next margin
  begins, and when the venue next opens, in its local time).
  """
  @type status() ::
          :open | {:margin, non_neg_integer()} | {:closed, pos_integer(), DateTime.t()}

  @doc """
  Returns where `now` falls for a venue with `hours`, in `time_zone`.

  It's open from opening time to closing time, and in a margin from an hour
  before opening and until an hour after closing, all inclusive. A margin is
  marked every 10 minutes from its start (an hour before opening, or closing
  time), which lands on its end too: opening time, or an hour after closing. With no hours
  known (`nil`), or none listed (`%{}`), it's always open, so the source is
  polled at any hour and its hours can be read again.
  """
  @spec status(Source.hours() | nil, String.t(), DateTime.t()) :: status()
  def status(hours, _time_zone, _now) when hours == nil or map_size(hours) == 0, do: :open

  def status(hours, time_zone, now) do
    windows = windows(hours, time_zone, now)

    cond do
      Enum.any?(windows, fn w -> within?(now, w.open, w.close) end) ->
        :open

      window = Enum.find(windows, fn w -> within?(now, w.from, w.to) end) ->
        {start, finish} =
          if before?(now, window.open),
            do: {window.from, window.open},
            else: {window.close, window.to}

        {:margin, until_next_mark(start, finish, now)}

      true ->
        next = next_window(windows, now)
        {:closed, DateTime.diff(next.from, now, :millisecond), next.open}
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

  defp within?(now, from, to), do: not before?(now, from) and not before?(to, now)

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
