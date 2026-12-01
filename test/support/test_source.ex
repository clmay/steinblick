defmodule Steinblick.TestSource do
  @moduledoc """
  A source for tests. An empty page has no taps, a page containing "garbled"
  won't parse, and any other page is one tap named after the page.
  """

  @behaviour Steinblick.Source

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
