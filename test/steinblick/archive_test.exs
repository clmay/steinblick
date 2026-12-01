defmodule Steinblick.ArchiveTest do
  use Steinblick.DataCase

  alias Steinblick.Archive

  describe "record_success/3" do
    test "saves the first snapshot for a source and records the check as changed" do
      {:ok, check} = Archive.record_success("bier_stein", "<html>taps</html>", [%{number: 1}])

      assert check.result == :changed
      assert %Archive.Snapshot{source: "bier_stein"} = Repo.preload(check, :snapshot).snapshot
    end

    test "records the check as unchanged when the taps match the latest snapshot" do
      taps = [%{number: 1}]
      {:ok, first} = Archive.record_success("bier_stein", "<html>first</html>", taps)
      {:ok, second} = Archive.record_success("bier_stein", "<html>second</html>", taps)

      assert second.result == :unchanged
      assert second.snapshot_id == first.snapshot_id
      assert Repo.aggregate(Archive.Snapshot, :count) == 1
    end
  end

  describe "latest_taps/1" do
    test "is nil before any snapshot" do
      assert Archive.latest_taps("bier_stein") == nil
    end

    test "is the latest snapshot's taps, as stored" do
      {:ok, _check} = Archive.record_success("bier_stein", "<html>1</html>", [%{number: 1}])
      {:ok, _check} = Archive.record_success("bier_stein", "<html>2</html>", [%{number: 2}])

      assert Archive.latest_taps("bier_stein") == [%{"number" => 2}]
    end
  end

  describe "record_failure/3" do
    test "records the check as an error, with the reason and no snapshot" do
      {:ok, check} = Archive.record_failure("bier_stein", {:status, 503})

      assert check.result == :error
      assert check.error == "{:status, 503}"
      assert check.snapshot_id == nil
      assert check.html_gz == nil
    end

    test "keeps the page that failed, gzipped" do
      {:ok, check} = Archive.record_failure("bier_stein", :no_taps, "<html>odd</html>")

      assert :zlib.gunzip(check.html_gz) == "<html>odd</html>"
    end
  end
end
