defmodule DevsnorteAdminBot.Repo.Migrations.HardenModerationAndMemberAccess do
  use Ecto.Migration

  def change do
    alter table(:actions) do
      add :infringement_id, references(:infringements)
      add :source, :string, null: false, default: "manual"
    end

    create index(:actions, [:infringement_id, :status])
    create index(:actions, [:member_id, :group_jid, :status, :kind])

    alter table(:infringements) do
      add :rule_version, :string, null: false, default: "legacy"
      add :decision_source, :string, null: false, default: "legacy"
    end

    create table(:memberships, primary_key: false) do
      add :member_id, references(:members), primary_key: true
      add :group_jid, :string, primary_key: true
      add :removed_at, :utc_datetime
    end

    create table(:member_identities, primary_key: false) do
      add :jid, :string, primary_key: true
      add :member_id, references(:members), null: false
    end

    create table(:appeals) do
      add :infringement_id, references(:infringements), null: false
      add :request, :text
      add :decision, :string
      add :reviewer, :string
      add :response, :text
      add :decided_at, :utc_datetime
      add :inserted_at, :utc_datetime, null: false
    end

    create unique_index(:appeals, [:infringement_id])
    create index(:appeals, [:decision, :inserted_at])

    create table(:audit_events) do
      add :actor, :string, null: false
      add :event, :string, null: false
      add :target, :string, null: false
      add :inserted_at, :utc_datetime, null: false
    end

    create index(:audit_events, [:inserted_at])

    create table(:bridge_receipts, primary_key: false) do
      add :nonce, :string, primary_key: true
      add :expires_at, :integer, null: false
    end

    create index(:bridge_receipts, [:expires_at])
    create index(:portal_grants, [:jid])
    create index(:portal_grants, [:alternate])
    execute("INSERT INTO member_identities SELECT jid,id FROM members", "SELECT 1")

    execute(
      """
      INSERT INTO memberships (member_id,group_jid,removed_at)
      SELECT member_id,group_jid,max(removed_at) FROM (
        SELECT member_id,group_jid,NULL AS removed_at FROM messages
        UNION ALL SELECT member_id,group_jid,updated_at FROM actions WHERE kind='remove_member' AND status='done'
      ) GROUP BY member_id,group_jid
      """,
      "SELECT 1"
    )

    execute(
      """
      UPDATE actions SET infringement_id=(SELECT id FROM infringements i WHERE i.message_id=actions.message_id AND i.member_id=actions.member_id),
        source=CASE WHEN kind='warn_stickers' OR (kind='remove_member' AND NOT EXISTS(SELECT 1 FROM infringements i WHERE i.message_id=actions.message_id)) THEN 'stickers' ELSE 'verdict' END
      WHERE message_id IS NOT NULL
      """,
      "SELECT 1"
    )

    execute(
      """
      INSERT INTO appeals (infringement_id,request,inserted_at,reviewer,decided_at,decision)
      SELECT id,appeal,coalesce(appealed_at,updated_at),coalesce(voided_by,upheld_by),coalesce(voided_at,upheld_at),
      CASE WHEN voided_at IS NOT NULL THEN 'void' WHEN upheld_at IS NOT NULL THEN 'uphold' END
      FROM infringements WHERE appeal IS NOT NULL
      """,
      "SELECT 1"
    )
  end
end
