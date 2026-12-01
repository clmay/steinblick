defmodule Steinblick.TestSource do
  @moduledoc """
  A source for tests. An empty page has no taps, a page containing "garbled"
  won't parse, and any other page is one tap named after the page. A tap is
  tap 1 unless it has a number, and full unless it has a fill.
  """

  @behaviour Steinblick.Source

  @impl true
  def describe_tap(tap) do
    {Map.get(tap, "number", 1), beer: tap["name"], fill: "#{Map.get(tap, "fill", 100)}% full"}
  end

  @impl true
  def id, do: "test"

  @impl true
  def parse(""), do: []

  def parse(html) do
    if html =~ "garbled", do: raise(ArgumentError, "unexpected layout")

    [%{name: html}]
  end

  @impl true
  def taplist_url, do: "https://example.com/taps"
end
