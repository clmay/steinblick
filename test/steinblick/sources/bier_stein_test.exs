defmodule Steinblick.Sources.BierSteinTest do
  use ExUnit.Case, async: true

  alias Steinblick.Sources.BierStein

  setup_all do
    %{taps: BierStein.parse(File.read!("test/fixtures/bier_stein.html"))}
  end

  describe "describe_tap/1" do
    test "gives the tap's number, then what's on it and the rest, as stored", %{taps: taps} do
      [_first, second | _rest] = taps |> JSON.encode!() |> JSON.decode!()

      assert BierStein.describe_tap(second) ==
               {2,
                beer: "Grains of Wrath Papermaker (Camas, WA)",
                style: "Pale Ale",
                abv: "5.8%",
                prices: "$2.25 4.5oz, $7.25 .5L, $6.00 16oz To Go",
                fill: "36% full"}
    end

    test "leaves out an origin or ABV the page doesn't give" do
      tap = %{
        "abv" => nil,
        "beer" => "Pils",
        "brewery" => "Somebody",
        "description" => "Pilsner",
        "fill_percent" => 100,
        "number" => 9,
        "origin" => nil,
        "prices" => []
      }

      assert {9, beer: "Somebody Pils", style: "Pilsner", abv: nil, prices: "", fill: "100% full"} =
               BierStein.describe_tap(tap)
    end
  end

  describe "hours_url/0" do
    test "is the tap list page, which lists the hours too" do
      assert BierStein.hours_url() == BierStein.taplist_url()
    end
  end

  describe "id/0" do
    test "is the name its history is archived under" do
      assert BierStein.id() == "bier_stein"
    end
  end

  describe "parse_hours/1" do
    test "reads the hours of operation from the page's footer, each weekday's in local time" do
      html = File.read!("test/fixtures/bier_stein.html")

      assert BierStein.parse_hours(html) ==
               {:ok,
                %{
                  1 => {~T[12:00:00], ~T[22:00:00]},
                  2 => {~T[12:00:00], ~T[22:00:00]},
                  3 => {~T[12:00:00], ~T[22:00:00]},
                  4 => {~T[12:00:00], ~T[22:00:00]},
                  5 => {~T[12:00:00], ~T[23:00:00]},
                  6 => {~T[12:00:00], ~T[23:00:00]},
                  7 => {~T[12:00:00], ~T[21:00:00]}
                }}
    end

    test "reads minutes, and spaces or none before am and pm" do
      html = footer(["Monday: 11:30am &#8211; 9:45 pm", "Tuesday: 11 am &#8211; 10pm"])

      assert BierStein.parse_hours(html) ==
               {:ok, %{1 => {~T[11:30:00], ~T[21:45:00]}, 2 => {~T[11:00:00], ~T[22:00:00]}}}
    end

    test "reads 12am as midnight and 12pm as noon" do
      html = footer(["Friday: 12pm &#8211; 12am"])

      assert BierStein.parse_hours(html) == {:ok, %{5 => {~T[12:00:00], ~T[00:00:00]}}}
    end

    test "leaves out a day it can't read, such as one marked closed" do
      html = footer(["Monday: Closed", "Tuesday: 12pm &#8211; 10pm"])

      assert BierStein.parse_hours(html) == {:ok, %{2 => {~T[12:00:00], ~T[22:00:00]}}}
    end

    test "returns an error, rather than raising, when the page has no hours" do
      assert BierStein.parse_hours("<html><body><p>No hours here</p></body></html>") == :error
    end
  end

  describe "time_zone/0" do
    test "is Eugene's" do
      assert BierStein.time_zone() == "America/Los_Angeles"
    end
  end

  describe "parse/1" do
    test "finds every tap by number, including gaps", %{taps: taps} do
      assert Enum.map(taps, & &1.number) == Enum.to_list(1..27) -- [8, 14, 24, 25]
    end

    test "reads brewery, beer and origin from each tap's heading", %{taps: taps} do
      assert %{brewery: "Bitburger", beer: "Drive N/A", origin: "Bitburg, Germany"} =
               Enum.find(taps, &(&1.number == 1))

      assert %{brewery: "Caldera", beer: "Root Beer", origin: nil} =
               Enum.find(taps, &(&1.number == 26))
    end

    test "trims stray whitespace from text", %{taps: taps} do
      assert %{origin: "Camas, WA"} = Enum.find(taps, &(&1.number == 2))
    end

    test "reads the description, with runs of spaces collapsed", %{taps: taps} do
      assert %{description: "Non-Alcoholic Pilsner"} = Enum.find(taps, &(&1.number == 1))

      assert %{description: "IPA - Hops (Citra, Simcoe, Centennial & Citra Cryo)"} =
               Enum.find(taps, &(&1.number == 3))
    end

    test "reads ABV as a number, or nil when the page leaves it blank", %{taps: taps} do
      assert Enum.find(taps, &(&1.number == 1)).abv == 0.0
      assert Enum.find(taps, &(&1.number == 2)).abv == 5.8
      assert Enum.find(taps, &(&1.number == 26)).abv == nil
    end

    test "reads fill percent as an integer", %{taps: taps} do
      assert Enum.find(taps, &(&1.number == 1)).fill_percent == 93
      assert Enum.find(taps, &(&1.number == 26)).fill_percent == 0
    end

    test "reads each size and its price in cents, in page order", %{taps: taps} do
      assert Enum.find(taps, &(&1.number == 1)).prices == [
               %{price_cents: 225, size: "4.5oz"},
               %{price_cents: 775, size: ".5L"},
               %{price_cents: 600, size: "16oz To Go"}
             ]
    end

    test "gives every tap the same keys, each with a value of the right type", %{taps: taps} do
      for tap <- taps do
        assert tap |> Map.keys() |> Enum.sort() ==
                 [:abv, :beer, :brewery, :description, :fill_percent, :number, :origin, :prices]

        assert is_float(tap.abv) or is_nil(tap.abv)
        assert tap.beer =~ ~r/\S/
        assert tap.brewery =~ ~r/\S/
        assert tap.description =~ ~r/\S/
        assert tap.fill_percent in 0..100
        assert is_integer(tap.number) and tap.number > 0
        assert is_nil(tap.origin) or tap.origin =~ ~r/\S/
        assert tap.prices != []

        for price <- tap.prices do
          assert price |> Map.keys() |> Enum.sort() == [:price_cents, :size]
          assert is_integer(price.price_cents) and price.price_cents > 0
          assert price.size =~ ~r/\S/
        end
      end
    end
  end

  defp footer(days) do
    items = Enum.map_join(days, "", &"<li>#{&1}</li>")

    """
    <html><body><div class="footer__info"><ul><li>
    <strong>HOURS OF OPERATION</strong><ul>#{items}</ul>
    </li></ul></div></body></html>
    """
  end
end
