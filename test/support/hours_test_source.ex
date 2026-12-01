defmodule Steinblick.HoursTestSource do
  @moduledoc """
  A source for tests that has hours of operation, kept in UTC so tests can
  reason about them easily. Its tap list page works like `Steinblick.TestSource`,
  and lists the hours too: `open 12:00-22:00` means those hours every day.
  """

  @behaviour Steinblick.Source

  @impl true
  def hours_url, do: taplist_url()

  @impl true
  def id, do: "hours_test"

  @impl true
  def parse(html), do: Steinblick.TestSource.parse(html)

  @impl true
  def parse_hours(html) do
    case Regex.run(~r/open (\d\d:\d\d)-(\d\d:\d\d)/, html) do
      [_, open, close] ->
        hours = {Time.from_iso8601!(open <> ":00"), Time.from_iso8601!(close <> ":00")}
        {:ok, Map.new(1..7, &{&1, hours})}

      nil ->
        :error
    end
  end

  @impl true
  def taplist_url, do: "https://example.com/taps"

  @impl true
  def time_zone, do: "Etc/UTC"
end
