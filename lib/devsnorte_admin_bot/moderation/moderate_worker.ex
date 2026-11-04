defmodule DevsnorteAdminBot.Moderation.ModerateWorker do
  @moduledoc """
  Classifies one message: Jev screens, Claude judges only what Jev flags, `Policy` decides.
  A Jev/Claude failure never punishes and never marks the message ok: it retries, and only
  on the final attempt marks the message `:error`.
  """
  use Oban.Worker, queue: :moderation, max_attempts: 10

  alias DevsnorteAdminBot.Moderation
  alias DevsnorteAdminBot.Moderation.{Judge, Message, Screen}
  alias DevsnorteAdminBot.Repo

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"message_id" => id}} = job) do
    message = Repo.get!(Message, id)

    cond do
      message.status != :pending ->
        :ok

      message.sender_is_admin or message.kind != :text or blank?(message.text) ->
        finish(message, :skipped)

      true ->
        classify(message, job)
    end
  end

  defp classify(message, job) do
    with {:ok, screen} <- Screen.screen(message.text),
         {:ok, _result} <- judge_if_flagged(message, screen) do
      :ok
    else
      {:error, reason} -> fail(message, job, reason)
    end
  end

  defp judge_if_flagged(message, screen) do
    if Screen.flagged?(screen) do
      with {:ok, verdict} <- Judge.judge(message.text) do
        Moderation.apply_verdict(message, screen, verdict, "bot")
      end
    else
      Moderation.finish(message, :ok, screen: screen)
    end
  end

  defp fail(message, %Oban.Job{attempt: attempt, max_attempts: max}, _reason)
       when attempt >= max do
    finish(message, :error)
  end

  defp fail(_message, _job, reason), do: {:error, reason}

  defp finish(message, status) do
    with {:ok, _message} <- Moderation.finish(message, status), do: :ok
  end

  defp blank?(nil), do: true
  defp blank?(text), do: String.trim(text) == ""
end
