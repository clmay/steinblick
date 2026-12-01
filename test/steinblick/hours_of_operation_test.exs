defmodule Steinblick.HoursOfOperationTest do
  use Steinblick.DataCase

  alias Steinblick.HoursOfOperation

  @hours %{
    1 => {~T[12:00:00], ~T[22:00:00]},
    5 => {~T[12:00:00], ~T[01:30:00]}
  }

  @read_at ~U[2026-11-30 20:00:00.000000Z]

  describe "latest/1" do
    test "is none before any hours have been recorded" do
      assert HoursOfOperation.latest("bier_stein") == :none
    end

    test "returns the hours last recorded, exactly as they were, and when they were read" do
      :ok = HoursOfOperation.record("bier_stein", @hours, @read_at)

      assert HoursOfOperation.latest("bier_stein") == {:ok, @hours, @read_at}
    end

    test "keeps each source's hours apart" do
      :ok = HoursOfOperation.record("bier_stein", @hours, @read_at)

      assert HoursOfOperation.latest("other") == :none
    end

    test "returns the error, rather than raising, when the database fails" do
      Repo.query!("DROP TABLE hours_of_operation")

      assert {:error, %Exqlite.Error{}} = HoursOfOperation.latest("bier_stein")
    end
  end

  describe "record/3" do
    test "replaces the hours recorded before" do
      later = DateTime.add(@read_at, 1, :day)
      :ok = HoursOfOperation.record("bier_stein", @hours, @read_at)
      :ok = HoursOfOperation.record("bier_stein", %{7 => {~T[12:00:00], ~T[21:00:00]}}, later)

      assert HoursOfOperation.latest("bier_stein") ==
               {:ok, %{7 => {~T[12:00:00], ~T[21:00:00]}}, later}
    end

    test "takes a time given to the second" do
      :ok = HoursOfOperation.record("bier_stein", @hours, ~U[2026-11-30 20:00:00Z])

      assert {:ok, @hours, read_at} = HoursOfOperation.latest("bier_stein")
      assert DateTime.compare(read_at, ~U[2026-11-30 20:00:00Z]) == :eq
    end

    test "stamps when the row was first written, and when it was last updated" do
      :ok = HoursOfOperation.record("bier_stein", @hours, @read_at)
      first = Repo.get_by!(HoursOfOperation.Listing, source: "bier_stein")
      assert first.inserted_at == first.updated_at

      yesterday = DateTime.add(first.inserted_at, -1, :day)

      Repo.update_all(HoursOfOperation.Listing,
        set: [inserted_at: yesterday, updated_at: yesterday]
      )

      :ok = HoursOfOperation.record("bier_stein", @hours, @read_at)

      second = Repo.get_by!(HoursOfOperation.Listing, source: "bier_stein")
      assert second.inserted_at == yesterday
      assert DateTime.compare(second.updated_at, yesterday) == :gt
    end

    test "returns the error, rather than raising, when the database fails" do
      Repo.query!("DROP TABLE hours_of_operation")

      assert {:error, %Exqlite.Error{}} = HoursOfOperation.record("bier_stein", @hours, @read_at)
    end
  end

  describe "describe/1" do
    test "groups days in a row with the same hours" do
      hours = %{
        1 => {~T[12:00:00], ~T[22:00:00]},
        2 => {~T[12:00:00], ~T[22:00:00]},
        3 => {~T[12:00:00], ~T[22:00:00]},
        4 => {~T[12:00:00], ~T[22:00:00]},
        5 => {~T[12:00:00], ~T[23:00:00]},
        6 => {~T[12:00:00], ~T[23:00:00]},
        7 => {~T[12:00:00], ~T[21:00:00]}
      }

      assert HoursOfOperation.describe(hours) ==
               "Mon–Thu 12:00pm–10:00pm, Fri–Sat 12:00pm–11:00pm, Sun 12:00pm–9:00pm"
    end

    test "says which days are closed, and gives midnight as 12:00am" do
      hours = %{1 => {~T[16:30:00], ~T[00:00:00]}, 3 => {~T[16:30:00], ~T[00:00:00]}}

      assert HoursOfOperation.describe(hours) ==
               "Mon 4:30pm–12:00am, Tue closed, Wed 4:30pm–12:00am, Thu–Sun closed"
    end
  end

  describe "describe_changes/2" do
    test "gives each day that changed, as it is and as it was" do
      before = %{5 => {~T[12:00:00], ~T[23:00:00]}, 6 => {~T[12:00:00], ~T[23:00:00]}}
      now = %{5 => {~T[12:00:00], ~T[00:00:00]}}

      assert HoursOfOperation.describe_changes(before, now) ==
               "Fri 12:00pm–12:00am, was 12:00pm–11:00pm; Sat closed, was 12:00pm–11:00pm"
    end

    test "is nil when nothing changed" do
      hours = %{1 => {~T[12:00:00], ~T[22:00:00]}}

      assert HoursOfOperation.describe_changes(hours, hours) == nil
    end
  end
end
