defmodule Steinblick.Archive.Check do
  @moduledoc """
  One poll of a source, whatever happened. `:changed` and `:unchanged` point
  at the snapshot that matched the page; `:error` has no snapshot and keeps
  the reason the poll failed in `error`.
  """

  use Ecto.Schema

  alias Steinblick.Archive.Snapshot

  @type t() :: %__MODULE__{}

  schema "checks" do
    field :error, :string
    field :result, Ecto.Enum, values: [:changed, :error, :unchanged]
    field :source, :string

    belongs_to :snapshot, Snapshot

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
