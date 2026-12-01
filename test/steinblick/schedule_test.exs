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

  defp at(date, time), do: DateTime.new!(date, time, @tz)

  describe "status/3" do
    test "is open, any time, when no hours are known" do
      # Monday 3am PST
      assert Schedule.status(nil, @tz, ~U[2026-11-30 11:00:00Z]) == {:open, nil}
    end

    test "is open, any time, when the hours list no day at all, so they can be read again" do
      # Monday 3am PST
      assert Schedule.status(%{}, @tz, ~U[2026-11-30 11:00:00Z]) == {:open, nil}
    end

    test "is open from opening time until just before closing time, saying when it closes" do
      closes = at(~D[2026-11-30], ~T[22:00:00])

      # Monday 12pm, 3pm and 9:59:59pm PST
      assert Schedule.status(@hours, @tz, ~U[2026-11-30 20:00:00Z]) == {:open, closes}
      assert Schedule.status(@hours, @tz, ~U[2026-11-30 23:00:00Z]) == {:open, closes}
      assert Schedule.status(@hours, @tz, ~U[2026-12-01 05:59:59Z]) == {:open, closes}
    end

    test "is in the margin from exactly an hour before opening, saying when it opens" do
      opens = at(~D[2026-11-30], ~T[12:00:00])

      # Monday 11am and 11:59:59am PST
      assert Schedule.status(@hours, @tz, ~U[2026-11-30 19:00:00Z]) ==
               {:before_opening, 10 * @minute_ms, opens}

      assert Schedule.status(@hours, @tz, ~U[2026-11-30 19:59:59Z]) ==
               {:before_opening, 1000, opens}
    end

    test "in a margin, counts to the next 10-minute mark from the margin's start" do
      # Monday 11:03:20am PST, next mark 11:10am; 11:10am exactly, next mark 11:20am
      assert {:before_opening, 400_000, _opens_at} =
               Schedule.status(@hours, @tz, ~U[2026-11-30 19:03:20Z])

      assert {:before_opening, 600_000, _opens_at} =
               Schedule.status(@hours, @tz, ~U[2026-11-30 19:10:00Z])
    end

    test "counts the marks from opening time, when it isn't on the hour" do
      # Monday 11:45am PST opening: marks at 10:45, 10:55 … 11:45am
      quarter_to = %{1 => {~T[11:45:00], ~T[22:00:00]}}

      assert {:before_opening, 300_000, _opens_at} =
               Schedule.status(quarter_to, @tz, ~U[2026-11-30 18:50:00Z])
    end

    test "counts the marks after closing from closing time" do
      # Monday 10:30pm close: 10:42pm PST, next mark 10:50pm
      half_past = %{1 => {~T[12:00:00], ~T[22:30:00]}}

      assert {:after_closing, 480_000, _closed_at, _until} =
               Schedule.status(half_past, @tz, ~U[2026-12-01 06:42:00Z])
    end

    test "is closed just before that, until the margin begins, saying when it opens" do
      # Monday 10:59:59am PST
      assert Schedule.status(@hours, @tz, ~U[2026-11-30 18:59:59Z]) ==
               {:closed, 1000, at(~D[2026-11-30], ~T[12:00:00])}
    end

    test "is in the margin from closing time, its first mark, saying when it closed and ends" do
      closed = at(~D[2026-11-30], ~T[22:00:00])
      until = at(~D[2026-11-30], ~T[23:00:00])

      # Monday 10pm and 10:00:01pm PST
      assert Schedule.status(@hours, @tz, ~U[2026-12-01 06:00:00Z]) ==
               {:after_closing, 10 * @minute_ms, closed, until}

      assert Schedule.status(@hours, @tz, ~U[2026-12-01 06:00:01Z]) ==
               {:after_closing, 10 * @minute_ms - 1000, closed, until}
    end

    test "at the margin's last mark, an hour after closing, counts to the next margin" do
      # Monday 11pm PST, until Tuesday 11am PST
      assert Schedule.status(@hours, @tz, ~U[2026-12-01 07:00:00Z]) ==
               {:last, 12 * @hour_ms, at(~D[2026-12-01], ~T[12:00:00])}
    end

    test "keeps the last mark for a minute after it, as a poll can land a little late" do
      # Monday 11:00:30pm PST
      assert Schedule.status(@hours, @tz, ~U[2026-12-01 07:00:30Z]) ==
               {:last, 12 * @hour_ms - 30_000, at(~D[2026-12-01], ~T[12:00:00])}
    end

    test "is closed after that, until an hour before the next day's opening" do
      # Monday 11:01pm PST, until Tuesday 11am PST
      assert Schedule.status(@hours, @tz, ~U[2026-12-01 07:01:00Z]) ==
               {:closed, 12 * @hour_ms - 60_000, at(~D[2026-12-01], ~T[12:00:00])}
    end

    test "carries the margin past midnight when the hour after closing runs into it" do
      # Friday 11pm close: margin until Saturday 12am PST
      assert Schedule.status(@hours, @tz, ~U[2026-12-05 08:00:00Z]) ==
               {:last, 11 * @hour_ms, at(~D[2026-12-05], ~T[12:00:00])}

      assert Schedule.status(@hours, @tz, ~U[2026-12-05 08:01:00Z]) ==
               {:closed, 11 * @hour_ms - 60_000, at(~D[2026-12-05], ~T[12:00:00])}
    end

    test "reads a closing time earlier than the opening time as after midnight" do
      late = %{5 => {~T[12:00:00], ~T[01:30:00]}}

      # Saturday 1am PST is still within Friday's hours; 2:30am PST ends the margin
      assert Schedule.status(late, @tz, ~U[2026-12-05 09:00:00Z]) ==
               {:open, at(~D[2026-12-05], ~T[01:30:00])}

      assert {:last, _wait, opens} = Schedule.status(late, @tz, ~U[2026-12-05 10:30:00Z])
      assert opens == at(~D[2026-12-11], ~T[12:00:00])
    end

    test "skips days the venue is closed" do
      no_tuesday = Map.delete(@hours, 2)

      # Monday 11:01pm PST, until Wednesday 11am PST
      assert Schedule.status(no_tuesday, @tz, ~U[2026-12-01 07:01:00Z]) ==
               {:closed, 36 * @hour_ms - 60_000, at(~D[2026-12-02], ~T[12:00:00])}
    end

    test "follows the change to daylight saving time" do
      # Sunday March 8, 3am PDT (just after the change), until 11am PDT: 8 hours, not 9
      assert Schedule.status(@hours, @tz, ~U[2026-03-08 10:00:00Z]) ==
               {:closed, 8 * @hour_ms, at(~D[2026-03-08], ~T[12:00:00])}
    end

    test "follows the change back to standard time" do
      # Sunday November 1, 3am PST (just after the change), until 11am PST: 8 hours, not 7
      assert Schedule.status(@hours, @tz, ~U[2026-11-01 11:00:00Z]) ==
               {:closed, 8 * @hour_ms, at(~D[2026-11-01], ~T[12:00:00])}
    end
  end

  # Times as the venue keeps them.
  defp local(date, time), do: DateTime.new!(date, time, @tz)

  describe "next_check/3" do
    test "checks every 10 minutes in the hour before opening, from an hour before" do
      # Monday, before 11am PST, then on each mark to 11:50am
      assert next(~U[2026-11-30 18:59:59Z]) == local(~D[2026-11-30], ~T[11:00:00])
      assert next(~U[2026-11-30 19:00:00Z]) == local(~D[2026-11-30], ~T[11:10:00])
      assert next(~U[2026-11-30 19:03:20Z]) == local(~D[2026-11-30], ~T[11:10:00])
      assert next(~U[2026-11-30 19:40:00Z]) == local(~D[2026-11-30], ~T[11:50:00])
    end

    test "checks every minute while open, from opening time" do
      assert next(~U[2026-11-30 19:50:00Z]) == local(~D[2026-11-30], ~T[12:00:00])
      assert next(~U[2026-11-30 20:00:00Z]) == local(~D[2026-11-30], ~T[12:01:00])
      assert next(~U[2026-11-30 23:00:30Z]) == local(~D[2026-11-30], ~T[15:01:00])
      assert next(~U[2026-12-01 05:58:00Z]) == local(~D[2026-11-30], ~T[21:59:00])
    end

    test "checks every 10 minutes in the hour after closing, from closing time to an hour after" do
      assert next(~U[2026-12-01 05:59:00Z]) == local(~D[2026-11-30], ~T[22:00:00])
      assert next(~U[2026-12-01 06:00:00Z]) == local(~D[2026-11-30], ~T[22:10:00])
      assert next(~U[2026-12-01 06:50:00Z]) == local(~D[2026-11-30], ~T[23:00:00])
    end

    test "after the last check, an hour after closing, checks next an hour before opening" do
      assert next(~U[2026-12-01 07:00:00Z]) == local(~D[2026-12-01], ~T[11:00:00])
      assert next(~U[2026-12-01 11:00:00Z]) == local(~D[2026-12-01], ~T[11:00:00])
    end

    test "counts from the scheduled time, however late a check started" do
      # A check due at 11:10am that started at 11:10:06.5
      assert next(~U[2026-11-30 19:10:06.500000Z]) == local(~D[2026-11-30], ~T[11:20:00])
      # A check due at 12:01pm that started at 12:01:00.003
      assert next(~U[2026-11-30 20:01:00.003000Z]) == local(~D[2026-11-30], ~T[12:02:00])
    end

    test "after a check pushed off the schedule, resumes the schedule" do
      # A check due at 11:20am, held back to 11:25am
      assert next(~U[2026-11-30 19:25:00Z]) == local(~D[2026-11-30], ~T[11:30:00])
    end

    test "counts the marks from opening time when it isn't on the hour" do
      quarter_to = %{1 => {~T[11:45:00], ~T[22:00:00]}}

      assert next(~U[2026-11-30 18:50:00Z], quarter_to) == local(~D[2026-11-30], ~T[10:55:00])
      assert next(~U[2026-11-30 19:35:00Z], quarter_to) == local(~D[2026-11-30], ~T[11:45:00])
      assert next(~U[2026-11-30 19:45:00Z], quarter_to) == local(~D[2026-11-30], ~T[11:46:00])
    end

    test "counts the marks after closing from closing time" do
      half_past = %{1 => {~T[12:00:00], ~T[22:30:00]}}

      assert next(~U[2026-12-01 06:42:00Z], half_past) == local(~D[2026-11-30], ~T[22:50:00])
      assert next(~U[2026-12-01 07:20:00Z], half_past) == local(~D[2026-11-30], ~T[23:30:00])
    end

    test "skips days the venue is closed" do
      no_tuesday = Map.delete(@hours, 2)

      assert next(~U[2026-12-01 07:00:00Z], no_tuesday) == local(~D[2026-12-02], ~T[11:00:00])
    end

    test "reads a closing time earlier than the opening time as after midnight" do
      late = %{5 => {~T[12:00:00], ~T[01:30:00]}}

      # Saturday 1:29am PST, still open; then Friday's margin runs to 2:30am
      assert next(~U[2026-12-05 09:29:00Z], late) == local(~D[2026-12-05], ~T[01:30:00])
      assert next(~U[2026-12-05 10:20:00Z], late) == local(~D[2026-12-05], ~T[02:30:00])
      assert next(~U[2026-12-05 10:30:00Z], late) == local(~D[2026-12-11], ~T[11:00:00])
    end

    test "keeps to the next day's opening when it's within an hour of closing" do
      all_day = Map.new(1..7, &{&1, {~T[00:00:00], ~T[23:59:00]}})

      # Monday 11:59:30pm PST: midnight is Tuesday's opening, not a mark after closing
      assert next(~U[2026-12-01 07:59:30Z], all_day) == local(~D[2026-12-01], ~T[00:00:00])
    end

    test "follows the change to daylight saving time" do
      # Sunday March 8, 3am PDT: the margin begins at 11am PDT
      assert next(~U[2026-03-08 10:00:00Z]) == local(~D[2026-03-08], ~T[11:00:00])
    end

    test "follows the change back to standard time" do
      # Sunday November 1, 3am PST: the margin begins at 11am PST
      assert next(~U[2026-11-01 11:00:00Z]) == local(~D[2026-11-01], ~T[11:00:00])
    end

    test "gives the time in UTC, whatever the venue's time zone" do
      assert %DateTime{time_zone: "Etc/UTC"} =
               Schedule.next_check(@hours, @tz, ~U[2026-11-30 18:59:59Z])
    end

    test "checks every minute, on the minute, when no hours are known" do
      assert Schedule.next_check(nil, @tz, ~U[2026-11-30 11:00:30Z]) == ~U[2026-11-30 11:01:00Z]
      assert Schedule.next_check(%{}, @tz, ~U[2026-11-30 11:01:00Z]) == ~U[2026-11-30 11:02:00Z]
    end
  end

  describe "period/3" do
    test "is before opening from an hour before opening, until opening" do
      opens = local(~D[2026-11-30], ~T[12:00:00])

      assert period(~U[2026-11-30 19:00:00Z]) == {:before_opening, opens}
      assert period(~U[2026-11-30 19:59:59Z]) == {:before_opening, opens}
    end

    test "is open from opening time until closing time" do
      closes = local(~D[2026-11-30], ~T[22:00:00])

      assert period(~U[2026-11-30 20:00:00Z]) == {:open, closes}
      assert period(~U[2026-12-01 05:59:59Z]) == {:open, closes}
    end

    test "is after closing from closing time to an hour after, both included" do
      closed = local(~D[2026-11-30], ~T[22:00:00])
      ends = local(~D[2026-11-30], ~T[23:00:00])

      assert period(~U[2026-12-01 06:00:00Z]) == {:after_closing, closed, ends}
      assert period(~U[2026-12-01 07:00:00Z]) == {:after_closing, closed, ends}
    end

    test "is closed otherwise, until the next opening" do
      opens = local(~D[2026-12-01], ~T[12:00:00])

      assert period(~U[2026-12-01 07:00:01Z]) == {:closed, opens}
      assert period(~U[2026-12-01 11:00:00Z]) == {:closed, opens}
    end

    test "is before the next day's opening, not after closing, when both hold" do
      all_day = Map.new(1..7, &{&1, {~T[00:00:00], ~T[23:59:00]}})

      assert period(~U[2026-12-01 07:59:30Z], all_day) ==
               {:before_opening, local(~D[2026-12-01], ~T[00:00:00])}
    end

    test "is open at any hour when no hours are known" do
      assert Schedule.period(nil, @tz, ~U[2026-11-30 11:00:00Z]) == {:open, nil}
      assert Schedule.period(%{}, @tz, ~U[2026-11-30 11:00:00Z]) == {:open, nil}
    end
  end

  # In the venue's time zone, to compare with times as it keeps them.
  defp next(since, hours \\ @hours),
    do: hours |> Schedule.next_check(@tz, since) |> DateTime.shift_zone!(@tz)

  defp period(at, hours \\ @hours), do: Schedule.period(hours, @tz, at)
end
