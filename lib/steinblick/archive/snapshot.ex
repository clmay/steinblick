defmodule Steinblick.Archive.Snapshot do
  use Ecto.Schema

  schema "snapshots" do
    field :html_gz, :binary
    field :source, :string
    field :taps, {:array, :map}
    field :taps_sha256, :string

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
