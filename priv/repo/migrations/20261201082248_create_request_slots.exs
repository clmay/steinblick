defmodule Steinblick.Repo.Migrations.CreateRequestSlots do
  use Ecto.Migration

  def change do
    create table(:request_slots) do
      add :delay_ms, :integer, null: false, default: 0
      add :host, :string, null: false
      add :next_at, :utc_datetime_usec, null: false
    end

    create unique_index(:request_slots, [:host])
  end
end
