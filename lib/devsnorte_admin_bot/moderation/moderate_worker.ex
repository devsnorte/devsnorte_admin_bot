defmodule DevsnorteAdminBot.Moderation.ModerateWorker do
  use Oban.Worker, queue: :moderation, max_attempts: 10

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    # Task 8 implements classification
    :ok
  end
end
