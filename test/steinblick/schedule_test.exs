defmodule Steinblick.ScheduleTest do
  use ExUnit.Case, async: true

  alias Steinblick.Schedule

  @tz "America/Los_Angeles"

  # The Bier Stein's hours: Mon–Thu 12pm–10pm, Fri–Sat 12pm–11pm, Sun 12pm–9pm.
  @hours %{
    1 => {~T[12:00:00], ~T[22:00:00]},
    2 => {~T[12:00:00], ~T[22:00:00]},
    3 => {~T[12:00:00], ~T[22:00:00]},
    4 => {~T[12:00:00], ~T[22:00:00]},
    5 => {~T[12:00:00], ~T[23:00:00]},
    6 => {~T[12:00:00], ~T[23:00:00]},
    7 => {~T[12:00:00], ~T[21:00:00]}
  }

  @hour_ms 60 * 60 * 1000
  @minute_ms 60 * 1000

  defp opens(date, time), do: DateTime.new!(date, time, @tz)

  describe "status/3" do
    test "is open, any time, when no hours are known" do
      # Monday 3am PST
      assert Schedule.status(nil, @tz, ~U[2026-11-30 11:00:00Z]) == :open
    end

    test "is open, any time, when the hours list no day at all, so they can be read again" do
      # Monday 3am PST
      assert Schedule.status(%{}, @tz, ~U[2026-11-30 11:00:00Z]) == :open
    end

    test "is open from opening time until just before closing time" do
      # Monday 12pm, 3pm and 9:59:59pm PST
      assert Schedule.status(@hours, @tz, ~U[2026-11-30 20:00:00Z]) == :open
      assert Schedule.status(@hours, @tz, ~U[2026-11-30 23:00:00Z]) == :open
      assert Schedule.status(@hours, @tz, ~U[2026-12-01 05:59:59Z]) == :open
    end

    test "is in the margin from exactly an hour before opening, until opening" do
      # Monday 11am and 11:59:59am PST
      assert Schedule.status(@hours, @tz, ~U[2026-11-30 19:00:00Z]) == {:margin, 10 * @minute_ms}
      assert Schedule.status(@hours, @tz, ~U[2026-11-30 19:59:59Z]) == {:margin, 1000}
    end

    test "in a margin, counts to the next 10-minute mark from the margin's start" do
      # Monday 11:03:20am PST, next mark 11:10am; 11:10am exactly, next mark 11:20am
      assert Schedule.status(@hours, @tz, ~U[2026-11-30 19:03:20Z]) ==
               {:margin, 6 * @minute_ms + 40_000}

      assert Schedule.status(@hours, @tz, ~U[2026-11-30 19:10:00Z]) == {:margin, 10 * @minute_ms}
    end

    test "counts the marks from opening time, when it isn't on the hour" do
      # Monday 11:45am PST opening: marks at 10:45, 10:55 … 11:45am
      quarter_to = %{1 => {~T[11:45:00], ~T[22:00:00]}}

      assert Schedule.status(quarter_to, @tz, ~U[2026-11-30 18:50:00Z]) ==
               {:margin, 5 * @minute_ms}
    end

    test "counts the marks after closing from closing time" do
      # Monday 10:30pm close: 10:42pm PST, next mark 10:50pm
      half_past = %{1 => {~T[12:00:00], ~T[22:30:00]}}

      assert Schedule.status(half_past, @tz, ~U[2026-12-01 06:42:00Z]) ==
               {:margin, 8 * @minute_ms}
    end

    test "is closed just before that, until the margin begins, saying when it opens" do
      # Monday 10:59:59am PST
      assert Schedule.status(@hours, @tz, ~U[2026-11-30 18:59:59Z]) ==
               {:closed, 1000, opens(~D[2026-11-30], ~T[12:00:00])}
    end

    test "is in the margin from closing time, its first mark" do
      # Monday 10pm and 10:00:01pm PST
      assert Schedule.status(@hours, @tz, ~U[2026-12-01 06:00:00Z]) == {:margin, 10 * @minute_ms}

      assert Schedule.status(@hours, @tz, ~U[2026-12-01 06:00:01Z]) ==
               {:margin, 10 * @minute_ms - 1000}
    end

    test "at the margin's last mark, an hour after closing, counts to the next margin" do
      # Monday 11pm PST, until Tuesday 11am PST
      assert Schedule.status(@hours, @tz, ~U[2026-12-01 07:00:00Z]) ==
               {:last, 12 * @hour_ms, opens(~D[2026-12-01], ~T[12:00:00])}
    end

    test "keeps the last mark for a minute after it, as a poll can land a little late" do
      # Monday 11:00:30pm PST
      assert Schedule.status(@hours, @tz, ~U[2026-12-01 07:00:30Z]) ==
               {:last, 12 * @hour_ms - 30_000, opens(~D[2026-12-01], ~T[12:00:00])}
    end

    test "is closed after that, until an hour before the next day's opening" do
      # Monday 11:01pm PST, until Tuesday 11am PST
      assert Schedule.status(@hours, @tz, ~U[2026-12-01 07:01:00Z]) ==
               {:closed, 12 * @hour_ms - 60_000, opens(~D[2026-12-01], ~T[12:00:00])}
    end

    test "carries the margin past midnight when the hour after closing runs into it" do
      # Friday 11pm close: margin until Saturday 12am PST
      assert Schedule.status(@hours, @tz, ~U[2026-12-05 08:00:00Z]) ==
               {:last, 11 * @hour_ms, opens(~D[2026-12-05], ~T[12:00:00])}

      assert Schedule.status(@hours, @tz, ~U[2026-12-05 08:01:00Z]) ==
               {:closed, 11 * @hour_ms - 60_000, opens(~D[2026-12-05], ~T[12:00:00])}
    end

    test "reads a closing time earlier than the opening time as after midnight" do
      late = %{5 => {~T[12:00:00], ~T[01:30:00]}}

      # Saturday 1am PST is still within Friday's hours; 2:30am PST ends the margin
      assert Schedule.status(late, @tz, ~U[2026-12-05 09:00:00Z]) == :open
      assert {:last, _wait, opens} = Schedule.status(late, @tz, ~U[2026-12-05 10:30:00Z])
      assert opens == opens(~D[2026-12-11], ~T[12:00:00])
    end

    test "skips days the venue is closed" do
      no_tuesday = Map.delete(@hours, 2)

      # Monday 11:01pm PST, until Wednesday 11am PST
      assert Schedule.status(no_tuesday, @tz, ~U[2026-12-01 07:01:00Z]) ==
               {:closed, 36 * @hour_ms - 60_000, opens(~D[2026-12-02], ~T[12:00:00])}
    end

    test "follows the change to daylight saving time" do
      # Sunday March 8, 3am PDT (just after the change), until 11am PDT: 8 hours, not 9
      assert Schedule.status(@hours, @tz, ~U[2026-03-08 10:00:00Z]) ==
               {:closed, 8 * @hour_ms, opens(~D[2026-03-08], ~T[12:00:00])}
    end

    test "follows the change back to standard time" do
      # Sunday November 1, 3am PST (just after the change), until 11am PST: 8 hours, not 7
      assert Schedule.status(@hours, @tz, ~U[2026-11-01 11:00:00Z]) ==
               {:closed, 8 * @hour_ms, opens(~D[2026-11-01], ~T[12:00:00])}
    end
  end
end
