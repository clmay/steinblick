defmodule Steinblick.Repo.Migrations.CreateChecks do
  use Ecto.Migration

  def change do
    create table(:checks) do
      add :error, :string
      add :result, :string, null: false
      add :snapshot_id, references(:snapshots)
      add :source, :string, null: false

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:checks, [:source, :inserted_at])
    create index(:checks, [:snapshot_id])
  end
end
