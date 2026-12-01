defmodule Steinblick.Sources.BierStein do
  @moduledoc """
  Reads the tap list at https://thebierstein.com/draft-bottles/.
  """

  @behaviour Steinblick.Source

  @taplist_url "https://thebierstein.com/draft-bottles/"

  @impl true
  def id, do: "bier_stein"

  @doc """
  Parses the tap page's HTML into one map per tap, in page order.

  Each map has `:abv` (float or nil), `:beer`, `:brewery`, `:description`,
  `:fill_percent` (integer), `:number` (integer), `:origin` (nil if blank) and
  `:prices` (a list of `%{price_cents: integer, size: string}`).

  Raises if a tap isn't laid out as expected. Returns `[]` if the page has no
  taps at all.
  """
  @impl true
  @spec parse(String.t()) :: [map()]
  def parse(html) do
    html
    |> LazyHTML.from_document()
    |> LazyHTML.query(".list-menu-item")
    |> Enum.map(&parse_tap/1)
  end

  @doc """
  Returns the public address of the tap page.
  """
  @impl true
  @spec taplist_url() :: String.t()
  def taplist_url, do: @taplist_url

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(text), do: text

  defp clean(text), do: text |> String.replace(~r/\s+/u, " ") |> String.trim()

  defp parse_abv("ABV " <> number) do
    case Float.parse(number) do
      {abv, "%"} -> abv
      :error -> nil
    end
  end

  defp parse_price(row) do
    [size, "$" <> amount] =
      row
      |> LazyHTML.query("td")
      |> Enum.map(&LazyHTML.text/1)
      |> Enum.map(&clean/1)

    [dollars, cents] = String.split(amount, ".")

    %{price_cents: String.to_integer(dollars) * 100 + String.to_integer(cents), size: size}
  end

  defp parse_tap(item) do
    [heading, beer, origin] =
      item
      |> LazyHTML.query(".list-menu-item__head span")
      |> Enum.map(&LazyHTML.text/1)
      |> Enum.map(&clean/1)

    {number, "." <> brewery} = Integer.parse(heading)

    [description, abv | _] =
      item
      |> LazyHTML.query(".list-menu-item__body p")
      |> LazyHTML.text()
      |> String.split("|")
      |> Enum.map(&clean/1)

    {fill_percent, "%"} =
      item
      |> LazyHTML.query(".list-menu-item__progress strong")
      |> LazyHTML.text()
      |> clean()
      |> Integer.parse()

    prices =
      item
      |> LazyHTML.query(".list-menu-item__table tbody tr")
      |> Enum.map(&parse_price/1)

    %{
      abv: parse_abv(abv),
      beer: beer,
      brewery: String.trim(brewery),
      description: description,
      fill_percent: fill_percent,
      number: number,
      origin: blank_to_nil(origin),
      prices: prices
    }
  end
end
