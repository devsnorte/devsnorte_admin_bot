defmodule DevsnorteAdminBot.Repo.Migrations.TrackUsageAndDelivery do
  use Ecto.Migration

  def change do
    create table(:ai_usage) do
      add :provider, :string, null: false
      add :input, :integer, null: false
      add :output, :integer, null: false
      add :micro_usd, :integer
      add :inserted_at, :utc_datetime, null: false
    end

    create index(:ai_usage, [:inserted_at])
  end
end
