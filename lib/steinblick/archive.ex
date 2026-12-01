defmodule Steinblick.Archive do
  @moduledoc """
  Stores what each poll of a source found: the page and its parsed taps
  (snapshots), and a record of every poll (checks).
  """

  import Ecto.Query

  alias Steinblick.Archive.{Check, Snapshot}
  alias Steinblick.Repo

  @doc """
  Records a poll of `source` that failed, keeping `error` as readable text.

  Pass the page's `html` when one arrived but couldn't be used, such as a
  page that wouldn't parse; it's kept gzipped so the failure can be studied.
  """
  @spec record_failure(String.t(), term(), String.t() | nil) ::
          {:ok, Check.t()} | {:error, Ecto.Changeset.t()}
  def record_failure(source, error, html \\ nil) do
    Repo.insert(%Check{
      error: inspect(error),
      html_gz: html && :zlib.gzip(html),
      result: :error,
      source: source
    })
  end

  @doc """
  Records a poll of `source` that fetched and parsed the page.

  Saves a new snapshot only when `taps` differ from the source's latest one;
  either way, the check points at the snapshot that matches.
  """
  @spec record_success(String.t(), String.t(), [map()]) ::
          {:ok, Check.t()} | {:error, Ecto.Changeset.t()}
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

  @doc """
  Returns the taps of `source`'s latest snapshot, as stored (with string
  keys), or `nil` if it has none yet.
  """
  @spec latest_taps(String.t()) :: [map()] | nil
  def latest_taps(source) do
    with %Snapshot{taps: taps} <- latest_snapshot(source), do: taps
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
