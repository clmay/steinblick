defmodule Steinblick.Archive do
  @moduledoc """
  Stores what each poll of a source found: the page and its parsed taps
  (snapshots), and a record of every poll (checks).
  """

  import Ecto.Query

  alias Steinblick.Archive.{Check, Snapshot}
  alias Steinblick.Repo

  def record_failure(source, error, html \\ nil) do
    Repo.insert(%Check{
      error: inspect(error),
      html_gz: html && :zlib.gzip(html),
      result: :error,
      source: source
    })
  end

  def record_success(source, html, taps) do
    taps_sha256 = hash(taps)

    Repo.transact(fn ->
      case latest_snapshot(source) do
        %Snapshot{taps_sha256: ^taps_sha256} = snapshot ->
          Repo.insert(%Check{result: :unchanged, snapshot_id: snapshot.id, source: source})

        _ ->
          snapshot =
            Repo.insert!(%Snapshot{
              html_gz: :zlib.gzip(html),
              source: source,
              taps: taps,
              taps_sha256: taps_sha256
            })

          Repo.insert(%Check{result: :changed, snapshot_id: snapshot.id, source: source})
      end
    end)
  end

  defp hash(taps) do
    :sha256
    |> :crypto.hash(:erlang.term_to_binary(taps, [:deterministic]))
    |> Base.encode16(case: :lower)
  end

  defp latest_snapshot(source) do
    Snapshot
    |> where(source: ^source)
    |> order_by(desc: :inserted_at)
    |> limit(1)
    |> Repo.one()
  end
end
