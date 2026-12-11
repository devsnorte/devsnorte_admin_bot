defmodule DevsnorteAdminBot.Repo.Migrations.BackfillDevsNorteRankingWeek do
  use Ecto.Migration

  @worker "DevsnorteAdminBot.RankingTopicWorker"
  @week "2026-12-07"

  def up do
    group = Application.fetch_env!(:devsnorte_admin_bot, :moderation)[:live_group_jid]

    if is_binary(group) and group != "" do
      repo().insert!(
        Oban.Job.new(%{group: group, week_start: @week}, worker: @worker, queue: :ranking_topics)
      )
    end
  end

  def down do
    execute "DELETE FROM oban_jobs WHERE worker = '#{@worker}' AND json_extract(args, '$.week_start') = '#{@week}'"
  end
end
