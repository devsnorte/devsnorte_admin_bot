defmodule DevsnorteAdminBot.Repo.Migrations.TrackMessageRevisions do
  use Ecto.Migration

  def change do
    alter table(:messages) do
      add :edited_at, :utc_datetime_usec
      add :awaiting_original, :boolean, null: false, default: false
      add :revision, :integer, null: false, default: 0
    end
  end
end
