defmodule Steinblick.HoursTestSource do
  @moduledoc """
  A source for tests that has hours of operation, kept in UTC so tests can
  reason about them easily. Its tap list page works like `Steinblick.TestSource`.
  """

  @behaviour Steinblick.Source

  @impl true
  def hours_url, do: taplist_url()

  @impl true
  def id, do: "hours_test"

  @impl true
  def parse(html), do: Steinblick.TestSource.parse(html)

  @impl true
  def parse_hours(_html), do: :error

  @impl true
  def taplist_url, do: "https://example.com/taps"

  @impl true
  def time_zone, do: "Etc/UTC"
end
