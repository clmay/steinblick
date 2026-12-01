defmodule Steinblick.TapChangesTest do
  use ExUnit.Case, async: true

  alias Steinblick.{SeparateHoursTestSource, TapChanges, TestSource}

  # As TestSource describes them: tap 1 unless numbered, and full unless said.
  defp stored(tap), do: tap |> JSON.encode!() |> JSON.decode!()

  describe "describe/3" do
    test "lists every tap as added when there were none before" do
      assert TapChanges.describe(TestSource, nil, [%{name: "pils"}]) ==
               ["Tap 1: added pils, 100% full"]
    end

    test "is empty when nothing changed" do
      assert TapChanges.describe(TestSource, [stored(%{name: "pils"})], [%{name: "pils"}]) == []
    end

    test "gives the new beer in full, and names the one it replaced" do
      assert TapChanges.describe(TestSource, [stored(%{name: "pils"})], [%{name: "lager"}]) ==
               ["Tap 1: now lager, 100% full; was pils"]
    end

    test "gives only what changed when it's the same beer" do
      before = [stored(%{name: "pils", fill: 60})]

      assert TapChanges.describe(TestSource, before, [%{name: "pils", fill: 45}]) ==
               ["Tap 1: 45% full; was 60% full"]
    end

    test "names a tap that's gone" do
      before = [stored(%{name: "pils"}), stored(%{name: "stout", number: 2})]

      assert TapChanges.describe(TestSource, before, [%{name: "pils"}]) ==
               ["Tap 2: removed; was stout"]
    end

    test "lists changes in tap order" do
      after_ = [%{name: "stout", number: 2}, %{name: "pils"}]

      assert TapChanges.describe(TestSource, [], after_) ==
               ["Tap 1: added pils, 100% full", "Tap 2: added stout, 100% full"]
    end

    test "gives nothing for a source that can't describe its taps" do
      assert TapChanges.describe(SeparateHoursTestSource, nil, [%{name: "pils"}]) == []
    end
  end
end
