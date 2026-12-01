defmodule Steinblick.HoursOfOperation do
  @moduledoc """
  Remembers the hours of operation last read for each source, so the poller
  knows them even after a restart, before it has read them again.

  Neither function raises: a database failure comes back as an error, so that
  hours can never stop taps being archived.
  """

  import Ecto.Query

  alias Steinblick.HoursOfOperation.Listing
  alias Steinblick.Repo
  alias Steinblick.Source

  @doc """
  Returns the hours last recorded for `source_id`, and when they were read, or
  `:none` if none have been yet.
  """
  @spec latest(String.t()) ::
          {:ok, Source.hours(), DateTime.t()} | :none | {:error, Exception.t()}
  def latest(source_id) do
    case Listing
         |> where(source: ^source_id)
         |> select([l], {l.hours, l.read_at})
         |> Repo.one() do
      nil -> :none
      {hours, read_at} -> {:ok, decode(hours), read_at}
    end
  rescue
    exception -> {:error, exception}
  end

  @doc """
  Records `hours` as the ones read for `source_id` at `read_at`, replacing any
  before.
  """
  @spec record(String.t(), Source.hours(), DateTime.t()) :: :ok | {:error, Exception.t()}
  def record(source_id, hours, read_at) do
    now = DateTime.utc_now()

    # insert_all sets no timestamps itself; an update keeps `inserted_at`.
    {_count, _rows} =
      Repo.insert_all(
        Listing,
        [
          %{
            hours: encode(hours),
            inserted_at: now,
            read_at: microseconds(read_at),
            source: source_id,
            updated_at: now
          }
        ],
        conflict_target: :source,
        on_conflict: {:replace, [:hours, :read_at, :updated_at]}
      )

    :ok
  rescue
    exception -> {:error, exception}
  end

  @days ~w(Mon Tue Wed Thu Fri Sat Sun)

  @doc """
  Describes `hours` for the log, a week from Monday, grouping days in a row
  that keep the same hours: "Mon–Thu 12:00pm–10:00pm, Fri closed, …".
  """
  @spec describe(Source.hours()) :: String.t()
  def describe(hours) do
    1..7
    |> Enum.chunk_by(&hours[&1])
    |> Enum.map_join(", ", fn days ->
      "#{day_range(days)} #{span(hours[hd(days)])}"
    end)
  end

  @doc """
  Describes, for the log, each day whose hours differ from `before` to `now`,
  as they are and as they were, or returns `nil` if none do.
  """
  @spec describe_changes(Source.hours(), Source.hours()) :: String.t() | nil
  def describe_changes(before, now) do
    case Enum.reject(1..7, &(before[&1] == now[&1])) do
      [] ->
        nil

      days ->
        Enum.map_join(days, "; ", fn day ->
          "#{day_name(day)} #{span(now[day])}, was #{span(before[day])}"
        end)
    end
  end

  defp day_range([day]), do: day_name(day)
  defp day_range(days), do: "#{day_name(hd(days))}–#{day_name(List.last(days))}"

  defp day_name(day), do: Enum.at(@days, day - 1)

  defp span(nil), do: "closed"
  defp span({open, close}), do: "#{clock(open)}–#{clock(close)}"

  defp clock(time), do: Calendar.strftime(time, "%-I:%M%P")

  # The column keeps microseconds; any time given is stored as it is.
  defp microseconds(%DateTime{microsecond: {value, _precision}} = datetime),
    do: %{datetime | microsecond: {value, 6}}

  defp decode(hours) do
    Map.new(hours, fn {weekday, [open, close]} ->
      {String.to_integer(weekday), {Time.from_iso8601!(open), Time.from_iso8601!(close)}}
    end)
  end

  defp encode(hours) do
    Map.new(hours, fn {weekday, {open, close}} ->
      {Integer.to_string(weekday), [Time.to_iso8601(open), Time.to_iso8601(close)]}
    end)
  end
end
