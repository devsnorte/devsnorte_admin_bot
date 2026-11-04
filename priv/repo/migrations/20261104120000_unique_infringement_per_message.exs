defmodule DevsnorteAdminBot.Repo.Migrations.UniqueInfringementPerMessage do
  use Ecto.Migration

  # One message can be punished once. Manual strikes without a message stay unconstrained.
  def change do
    create unique_index(:infringements, [:message_id], where: "message_id IS NOT NULL")
  end
end
