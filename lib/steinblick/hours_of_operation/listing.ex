defmodule Steinblick.HoursOfOperation.Listing do
  @moduledoc """
  The hours of operation last read for a source, and when they were read
  (`read_at`). The hours are kept as JSON:
  `%{"1" => ["12:00:00", "22:00:00"]}`.
  """

  use Ecto.Schema

  schema "hours_of_operation" do
    field :hours, :map
    field :read_at, :utc_datetime_usec
    field :source, :string

    timestamps(type: :utc_datetime_usec)
  end
end
