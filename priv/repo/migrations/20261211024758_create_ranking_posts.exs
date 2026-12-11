defmodule DevsnorteAdminBot.Repo.Migrations.CreateRankingPosts do
  use Ecto.Migration

  def change do
    create table(:ranking_posts) do
      add :group_jid, :string, null: false
      add :posting_date, :date, null: false
      add :text, :text, null: false
      add :sent_at, :utc_datetime
    end

    create unique_index(:ranking_posts, [:group_jid, :posting_date])
  end
end
