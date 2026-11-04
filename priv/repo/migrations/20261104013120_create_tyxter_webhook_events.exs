defmodule DevsnorteAdminBot.Repo.Migrations.CreateTyxterWebhookEvents do
  use Ecto.Migration

  # Durable dedup log for Tyxter deliveries (at-least-once, keyed by tyxter-webhook-id).
  def change do
    create table(:tyxter_webhook_events, primary_key: false) do
      add :id, :string, primary_key: true
      add :type, :string, null: false
      add :payload, :text, null: false
      timestamps(type: :utc_datetime, updated_at: false)
    end
  end
end
