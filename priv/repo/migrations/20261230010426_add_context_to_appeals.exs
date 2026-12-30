defmodule DevsnorteAdminBot.Repo.Migrations.AddContextToAppeals do
  use Ecto.Migration

  def change do
    alter table(:appeals) do
      add :context, :string
    end
  end
end
