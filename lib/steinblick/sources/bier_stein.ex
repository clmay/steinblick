defmodule Steinblick.Sources.BierStein do
  @moduledoc """
  Reads the tap list at https://thebierstein.com/draft-bottles/, and the
  hours of operation listed in the footer of the same page.
  """

  @behaviour Steinblick.Source

  @taplist_url "https://thebierstein.com/draft-bottles/"

  @weekdays %{
    "monday" => 1,
    "tuesday" => 2,
    "wednesday" => 3,
    "thursday" => 4,
    "friday" => 5,
    "saturday" => 6,
    "sunday" => 7
  }

  @impl true
  def describe_tap(tap) do
    {tap["number"],
     beer: Enum.join([tap["brewery"], tap["beer"]], " ") <> origin(tap["origin"]),
     style: tap["description"],
     abv: tap["abv"] && "#{tap["abv"]}%",
     prices: Enum.map_join(tap["prices"], ", ", &price/1),
     fill: "#{tap["fill_percent"]}% full"}
  end

  defp origin(nil), do: ""
  defp origin(origin), do: " (#{origin})"

  defp price(%{"price_cents" => cents, "size" => size}) do
    "$#{div(cents, 100)}.#{cents |> rem(100) |> Integer.to_string() |> String.pad_leading(2, "0")} #{size}"
  end

  @impl true
  def hours_url, do: @taplist_url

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
  Reads the hours of operation listed in the page's footer, one line a day,
  such as `Sunday: 12pm – 9 pm`. A day it can't read, such as one marked
  closed, is left out. Returns `:error`, never raising, if it reads no day at
  all.
  """
  @impl true
  @spec parse_hours(String.t()) :: {:ok, Steinblick.Source.hours()} | :error
  def parse_hours(html) do
    hours =
      html
      |> LazyHTML.from_document()
      |> LazyHTML.query(".footer__info li li")
      |> Enum.flat_map(&(&1 |> LazyHTML.text() |> clean() |> parse_day()))
      |> Map.new()

    if hours == %{}, do: :error, else: {:ok, hours}
  rescue
    _exception -> :error
  end

  @doc """
  Returns the public address of the tap page.
  """
  @impl true
  @spec taplist_url() :: String.t()
  def taplist_url, do: @taplist_url

  @impl true
  def time_zone, do: "America/Los_Angeles"

  defp blank_to_nil(""), do: nil
  defp blank_to_nil(text), do: text

  defp clean(text), do: text |> String.replace(~r/\s+/u, " ") |> String.trim()

  defp parse_abv("ABV " <> number) do
    case Float.parse(number) do
      {abv, "%"} -> abv
      :error -> nil
    end
  end

  defp parse_day(line) do
    with [_, day, open, close] <- Regex.run(~r/^(\w+):\s*(.+?)\s*[–—-]\s*(.+)$/u, line),
         {:ok, weekday} <- Map.fetch(@weekdays, String.downcase(day)),
         {:ok, open} <- parse_time(open),
         {:ok, close} <- parse_time(close) do
      [{weekday, {open, close}}]
    else
      _ -> []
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

  # 12am is midnight and 12pm is noon.
  defp parse_time(text) do
    case Regex.run(~r/^(\d{1,2})(?::(\d{2}))?\s*([ap])\.?m\.?$/i, text) do
      [_, hour, minutes, meridiem] ->
        hour = rem(String.to_integer(hour), 12)
        hour = if String.downcase(meridiem) == "p", do: hour + 12, else: hour
        Time.new(hour, if(minutes == "", do: 0, else: String.to_integer(minutes)), 0)

      nil ->
        :error
    end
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
