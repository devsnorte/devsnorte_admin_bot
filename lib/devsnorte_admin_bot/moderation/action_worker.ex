defmodule DevsnorteAdminBot.Moderation.ActionWorker do
  use Oban.Worker, queue: :actions, max_attempts: 5

  @impl Oban.Worker
  def perform(%Oban.Job{}), do: :ok
end
