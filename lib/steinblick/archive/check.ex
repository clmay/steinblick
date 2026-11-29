defmodule Steinblick.Archive.Check do
  use Ecto.Schema

  alias Steinblick.Archive.Snapshot

  schema "checks" do
    field :error, :string
    field :html_gz, :binary
    field :result, Ecto.Enum, values: [:changed, :error, :unchanged]
    field :source, :string

    belongs_to :snapshot, Snapshot

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
