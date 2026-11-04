defmodule DevsnorteAdminBot.Repo.Migrations.AddOban do
  use Ecto.Migration

  def up, do: Oban.Migration.up()

  # Version 1 is the first Oban migration; this removes every Oban table.
  def down, do: Oban.Migration.down(version: 1)
end
