defmodule DevsnorteAdminBot.Repo.Migrations.KeepOriginalSenderForRevocations do
  use Ecto.Migration

  def change do
    alter table(:messages) do
      add :sender_jid, :string
    end
  end
end
