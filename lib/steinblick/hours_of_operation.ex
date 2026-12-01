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
  Returns the hours last recorded for `source_id`, or `:none` if none have
  been yet.
  """
  @spec latest(String.t()) :: {:ok, Source.hours()} | :none | {:error, Exception.t()}
  def latest(source_id) do
    case Listing |> where(source: ^source_id) |> select([l], l.hours) |> Repo.one() do
      nil -> :none
      hours -> {:ok, decode(hours)}
    end
  rescue
    exception -> {:error, exception}
  end

  @doc """
  Records `hours` as the ones last read for `source_id`, replacing any before.
  """
  @spec record(String.t(), Source.hours()) :: :ok | {:error, Exception.t()}
  def record(source_id, hours) do
    now = DateTime.utc_now()

    # insert_all sets no timestamps itself; an update keeps `inserted_at`.
    {_count, _rows} =
      Repo.insert_all(
        Listing,
        [
          %{
            hours: encode(hours),
            inserted_at: now,
            read_at: now,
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
