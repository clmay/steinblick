defmodule Steinblick.RateLimit.Slot do
  @moduledoc """
  The earliest time Steinblick may next send a request to a site, and the
  delay the site asks for between requests.
  """

  use Ecto.Schema

  schema "request_slots" do
    field :delay_ms, :integer, default: 0
    field :host, :string
    field :next_at, :utc_datetime_usec

    timestamps(type: :utc_datetime_usec)
  end
end
