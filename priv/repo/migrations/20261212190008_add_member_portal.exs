defmodule DevsnorteAdminBot.Repo.Migrations.AddMemberPortal do
  use Ecto.Migration

  def change do
    create table(:portal_grants, primary_key: false) do
      add :code_hash, :string, primary_key: true
      add :session_hash, :string
      add :jid, :string, null: false
      add :alternate, :string
      add :expires_at, :integer, null: false
    end

    create unique_index(:portal_grants, [:session_hash])
    create index(:portal_grants, [:expires_at])

    alter table(:infringements) do
      add :appeal, :text
      add :appealed_at, :utc_datetime
      add :upheld_at, :utc_datetime
      add :upheld_by, :string
    end
  end
end
