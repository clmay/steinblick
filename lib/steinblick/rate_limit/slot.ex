defmodule Steinblick.RateLimit.Slot do
  @moduledoc """
  The earliest time Steinblick may next send a request to a site.
  """

  use Ecto.Schema

  schema "request_slots" do
    field :host, :string
    field :next_at, :utc_datetime_usec
  end
end
