defmodule Steinblick.Repo.Migrations.CreateArchive do
  use Ecto.Migration

  def change do
    create table(:snapshots) do
      add :html_gz, :binary, null: false
      add :source, :string, null: false
      add :taps, {:array, :map}, null: false
      add :taps_sha256, :string, null: false

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:snapshots, [:source, :inserted_at])

    create table(:checks) do
      add :error, :string
      add :html_gz, :binary
      add :result, :string, null: false
      add :snapshot_id, references(:snapshots)
      add :source, :string, null: false

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:checks, [:source, :inserted_at])
    create index(:checks, [:snapshot_id])
  end
end
