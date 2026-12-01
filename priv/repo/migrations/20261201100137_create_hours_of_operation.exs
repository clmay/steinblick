defmodule Steinblick.Repo.Migrations.CreateHoursOfOperation do
  use Ecto.Migration

  def change do
    create table(:hours_of_operation) do
      add :hours, :map, null: false
      add :read_at, :utc_datetime_usec, null: false
      add :source, :string, null: false

      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:hours_of_operation, [:source])
  end
end
