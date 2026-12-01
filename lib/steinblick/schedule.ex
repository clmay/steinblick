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
