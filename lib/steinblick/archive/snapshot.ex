defmodule Steinblick.Archive.Snapshot do
  @moduledoc """
  One version of a source's tap list. A new snapshot is saved only when the
  parsed taps differ from the source's latest one. It keeps the page itself
  (gzipped), so the taps can be parsed again later.
  """

  use Ecto.Schema

  schema "snapshots" do
    field :html_gz, :binary
    field :source, :string
    field :taps, {:array, :map}
    field :taps_sha256, :string

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
