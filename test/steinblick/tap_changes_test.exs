defmodule Steinblick.TapChangesTest do
  use ExUnit.Case, async: true

  alias Steinblick.{SeparateHoursTestSource, TapChanges, TestSource}
  alias Steinblick.Sources.BierStein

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

    test "names the beer it replaced, and gives the new one in full" do
      assert TapChanges.describe(TestSource, [stored(%{name: "pils"})], [%{name: "lager"}]) ==
               ["Tap 1: pils → lager, 100% full"]
    end

    test "gives only what changed when it's the same beer" do
      before = [stored(%{name: "pils", fill: 60})]

      assert TapChanges.describe(TestSource, before, [%{name: "pils", fill: 45}]) ==
               ["Tap 1: 60% full → 45% full"]
    end

    test "names a tap that's gone" do
      before = [stored(%{name: "pils"}), stored(%{name: "stout", number: 2})]

      assert TapChanges.describe(TestSource, before, [%{name: "pils"}]) ==
               ["Tap 2: removed stout"]
    end

    test "gives each part that changed, old then new, for the same beer" do
      before = [stored(bier_stein_tap(abv: 5.0, fill_percent: 40))]
      now = [bier_stein_tap(abv: 6.7, fill_percent: 35)]

      assert TapChanges.describe(BierStein, before, now) == [
               "Tap 9: 5.0% → 6.7%; 40% full → 35% full"
             ]
    end

    test "names a part that's blank instead of leaving it out" do
      before = [stored(bier_stein_tap(abv: nil, prices: []))]
      now = [bier_stein_tap(abv: 0.0, prices: [%{price_cents: 700, size: ".5L"}])]

      assert TapChanges.describe(BierStein, before, now) ==
               ["Tap 9: no ABV → 0.0%; no prices → $7.00 .5L"]

      assert TapChanges.describe(BierStein, [stored(hd(now))], [bier_stein_tap(abv: nil)]) ==
               ["Tap 9: 0.0% → no ABV; $7.00 .5L → no prices"]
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

  # A Bier Stein tap as parsed, with any fields given changed.
  defp bier_stein_tap(changes) do
    Map.merge(
      %{
        abv: 5.0,
        beer: "Pils",
        brewery: "Somebody",
        description: "Pilsner",
        fill_percent: 100,
        number: 9,
        origin: nil,
        prices: []
      },
      Map.new(changes)
    )
  end
end
