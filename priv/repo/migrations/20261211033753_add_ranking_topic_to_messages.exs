defmodule DevsnorteAdminBot.Repo.Migrations.AddRankingTopicToMessages do
  use Ecto.Migration

  def up do
    alter table(:messages) do
      add :ranking_topic, :string
    end

    flush()
    execute "UPDATE messages SET ranking_topic = 'legacy'"
  end

  def down do
    alter table(:messages) do
      remove :ranking_topic
    end
  end
end
