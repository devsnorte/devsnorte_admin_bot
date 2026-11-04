defmodule DevsnorteAdminBot.Repo.Migrations.CreateModerationTables do
  use Ecto.Migration

  def change do
    create table(:members) do
      add :jid, :string, null: false
      add :phone, :string
      add :name, :string
      add :status, :string, null: false, default: "active"
      add :removed_at, :utc_datetime
      timestamps(type: :utc_datetime)
    end

    create unique_index(:members, [:jid])

    create table(:messages, primary_key: false) do
      add :id, :string, primary_key: true
      add :group_jid, :string, null: false
      add :member_id, references(:members, on_delete: :restrict), null: false
      add :sender_is_admin, :boolean, null: false, default: false
      add :kind, :string, null: false
      add :text, :text
      add :sent_at, :utc_datetime, null: false
      add :status, :string, null: false, default: "pending"
      add :screen, :map
      add :verdict, :map
      timestamps(type: :utc_datetime)
    end

    create index(:messages, [:member_id])
    create index(:messages, [:status])

    create table(:infringements) do
      add :member_id, references(:members, on_delete: :restrict), null: false
      add :message_id, references(:messages, type: :string, on_delete: :restrict)
      add :category, :string, null: false
      add :reason, :text
      add :created_by, :string, null: false
      add :voided_at, :utc_datetime
      add :voided_by, :string
      timestamps(type: :utc_datetime)
    end

    create index(:infringements, [:member_id, :inserted_at])

    create table(:actions) do
      add :kind, :string, null: false
      add :member_id, references(:members, on_delete: :restrict), null: false
      add :message_id, references(:messages, type: :string, on_delete: :restrict)
      add :group_jid, :string, null: false
      add :status, :string, null: false, default: "pending"
      add :error, :text
      add :created_by, :string, null: false
      timestamps(type: :utc_datetime)
    end

    create index(:actions, [:inserted_at])
  end
end
