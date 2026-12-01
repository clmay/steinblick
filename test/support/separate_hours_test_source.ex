defmodule Steinblick.SeparateHoursTestSource do
  @moduledoc """
  A source for tests whose hours of operation are on a page of their own,
  apart from its tap list page.
  """

  @behaviour Steinblick.Source

  @impl true
  def hours_url, do: "https://example.com/hours"

  @impl true
  def id, do: "separate_hours_test"

  @impl true
  def parse(html), do: Steinblick.TestSource.parse(html)

  @impl true
  def parse_hours(_html), do: :error

  @impl true
  def taplist_url, do: "https://example.com/taps"

  @impl true
  def time_zone, do: "Etc/UTC"
end
