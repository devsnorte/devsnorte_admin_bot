defmodule DevsnorteAdminBot.Repo.Migrations.IndexMessagesForGroupRankings do
  use Ecto.Migration

  def change do
    create index(:messages, [:group_jid, :sent_at])
  end
end
