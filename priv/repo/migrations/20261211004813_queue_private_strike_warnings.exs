defmodule DevsnorteAdminBot.Repo.Migrations.QueuePrivateStrikeWarnings do
  use Ecto.Migration

  @worker "DevsnorteAdminBot.Moderation.StrikeWarnings"

  def up do
    create unique_index(:actions, [:message_id],
             where: "kind = 'warn_member'",
             name: :unique_strike_warning
           )

    # The normal actions queue picks up existing members after the migration commits.
    repo().insert!(Oban.Job.new(%{}, worker: @worker, queue: :actions, max_attempts: 5))
  end

  def down do
    execute "DELETE FROM oban_jobs WHERE worker = '#{@worker}'"
    drop index(:actions, [:message_id], name: :unique_strike_warning)
  end
end
