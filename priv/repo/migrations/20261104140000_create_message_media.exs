defmodule DevsnorteAdminBot.Repo.Migrations.CreateMessageMedia do
  use Ecto.Migration

  def change do
    create table(:message_media) do
      add :message_id, references(:messages, type: :string, on_delete: :delete_all), null: false
      add :position, :integer, null: false
      add :mime, :string, null: false
      add :data, :binary, null: false
    end

    create unique_index(:message_media, [:message_id, :position])
  end
end
