defmodule Steinblick.Repo.Migrations.CreateSnapshots do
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
  end
end
