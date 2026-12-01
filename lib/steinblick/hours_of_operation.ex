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
