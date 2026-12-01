defmodule Steinblick.Sources.BierStein do
  @moduledoc """
  Reads the tap list at https://thebierstein.com/draft-bottles/.
  """

  @url "https://thebierstein.com/draft-bottles/"
  @user_agent "steinblick/#{Mix.Project.config()[:version]} (+https://github.com/clmay/steinblick)"

  @doc """
  Fetches the tap page once, without retrying, and returns its HTML.

  Returns `{:error, {:status, status}}` for any response other than 200, and
  `{:error, exception}` when no response arrives.
  """
  @spec fetch() :: {:ok, String.t()} | {:error, {:status, pos_integer()} | Exception.t()}
  def fetch do
    req_options =
      :steinblick
      |> Application.get_env(__MODULE__, [])
      |> Keyword.get(:req_options, [])
      |> Keyword.put(:retry, false)
      |> Keyword.put(:user_agent, @user_agent)

    case Req.get(@url, req_options) do
      {:ok, %Req.Response{status: 200, body: body}} -> {:ok, body}
      {:ok, %Req.Response{status: status}} -> {:error, {:status, status}}
      {:error, exception} -> {:error, exception}
    end
  end

  @doc """
  Parses the tap page's HTML into one map per tap, in page order.

  Each map has `:abv` (float or nil), `:beer`, `:brewery`, `:description`,
  `:fill_percent` (integer), `:number` (integer), `:origin` (nil if blank) and
  `:prices` (a list of `%{price_cents: integer, size: string}`).

  Raises if a tap isn't laid out as expected. Returns `[]` if the page has no
  taps at all.
  """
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
  @spec url() :: String.t()
  def url, do: @url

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
