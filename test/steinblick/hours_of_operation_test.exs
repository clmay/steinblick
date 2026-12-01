defmodule Steinblick.HoursOfOperationTest do
  use Steinblick.DataCase

  alias Steinblick.HoursOfOperation

  @hours %{
    1 => {~T[12:00:00], ~T[22:00:00]},
    5 => {~T[12:00:00], ~T[01:30:00]}
  }

  describe "latest/1" do
    test "is none before any hours have been recorded" do
      assert HoursOfOperation.latest("bier_stein") == :none
    end

    test "returns the hours last recorded, exactly as they were" do
      :ok = HoursOfOperation.record("bier_stein", @hours)

      assert HoursOfOperation.latest("bier_stein") == {:ok, @hours}
    end

    test "keeps each source's hours apart" do
      :ok = HoursOfOperation.record("bier_stein", @hours)

      assert HoursOfOperation.latest("other") == :none
    end

    test "returns the error, rather than raising, when the database fails" do
      Repo.query!("DROP TABLE hours_of_operation")

      assert {:error, %Exqlite.Error{}} = HoursOfOperation.latest("bier_stein")
    end
  end

  describe "record/2" do
    test "replaces the hours recorded before" do
      :ok = HoursOfOperation.record("bier_stein", @hours)
      :ok = HoursOfOperation.record("bier_stein", %{7 => {~T[12:00:00], ~T[21:00:00]}})

      assert HoursOfOperation.latest("bier_stein") == {:ok, %{7 => {~T[12:00:00], ~T[21:00:00]}}}
    end

    test "stamps when the row was first written, and when it was last updated" do
      :ok = HoursOfOperation.record("bier_stein", @hours)
      first = Repo.get_by!(HoursOfOperation.Listing, source: "bier_stein")
      assert first.inserted_at == first.updated_at

      yesterday = DateTime.add(first.inserted_at, -1, :day)

      Repo.update_all(HoursOfOperation.Listing,
        set: [inserted_at: yesterday, updated_at: yesterday]
      )

      :ok = HoursOfOperation.record("bier_stein", @hours)

      second = Repo.get_by!(HoursOfOperation.Listing, source: "bier_stein")
      assert second.inserted_at == yesterday
      assert DateTime.compare(second.updated_at, yesterday) == :gt
    end

    test "returns the error, rather than raising, when the database fails" do
      Repo.query!("DROP TABLE hours_of_operation")

      assert {:error, %Exqlite.Error{}} = HoursOfOperation.record("bier_stein", @hours)
    end
  end
end
