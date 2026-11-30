defmodule Steinblick.Sources.BierSteinTest do
  use ExUnit.Case, async: true

  alias Steinblick.Sources.BierStein

  setup_all do
    %{taps: BierStein.parse(File.read!("test/fixtures/bier_stein.html"))}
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

  describe "fetch/0" do
    test "returns the page HTML on a 200 response" do
      Req.Test.stub(BierStein, &Plug.Conn.send_resp(&1, 200, "<html>taps</html>"))

      assert BierStein.fetch() == {:ok, "<html>taps</html>"}
    end

    test "returns the status as an error on a non-200 response" do
      Req.Test.stub(BierStein, &Plug.Conn.send_resp(&1, 404, "Not Found"))

      assert BierStein.fetch() == {:error, {:status, 404}}
    end

    test "makes a single request, without retrying, on a server error" do
      Req.Test.expect(BierStein, &Plug.Conn.send_resp(&1, 503, "Service Unavailable"))

      assert BierStein.fetch() == {:error, {:status, 503}}
    end

    test "returns the error when no response arrives" do
      Req.Test.stub(BierStein, &Req.Test.transport_error(&1, :econnrefused))

      assert BierStein.fetch() == {:error, %Req.TransportError{reason: :econnrefused}}
    end

    test "identifies itself with a user agent" do
      Req.Test.stub(BierStein, fn conn ->
        assert Plug.Conn.get_req_header(conn, "user-agent") ==
                 [
                   "steinblick/#{Mix.Project.config()[:version]} (+https://github.com/clmay/steinblick)"
                 ]

        Plug.Conn.send_resp(conn, 200, "")
      end)

      BierStein.fetch()
    end
  end
end
