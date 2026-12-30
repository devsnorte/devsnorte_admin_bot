defmodule DevsnorteAdminBot.Moderation.ModerateWorker do
  @moduledoc """
  Applies group media rules directly, screens text with Jev and sends images
  and flagged text to the judge. Policy decides the outcome of each verdict.
  """
  use Oban.Worker, queue: :moderation, max_attempts: 10

  alias DevsnorteAdminBot.Moderation
  alias DevsnorteAdminBot.Moderation.{AIInput, Judge, Message, Policy, Screen}
  alias DevsnorteAdminBot.Repo

  @media_rules %{
    sound_sticker: {"sound_sticker", 100, "Figurinha com som no grupo."},
    audio: {"audio", 100, "Arquivo de áudio no grupo."},
    voice_note: {"voice_note", 100, "Mensagem de voz no grupo."},
    group_status:
      {"group_status", "high", "Status no grupo. Verifique se houve autorização dos admins."},
    pdf:
      {"piracy", "low",
       "PDF sem legenda. Confira se o material é gratuito e a distribuição é autorizada."}
  }

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"message_id" => id}} = job) do
    case Repo.get!(Message, id) do
      %Message{status: :pending} = message -> process(message, job)
      _ -> :ok
    end
  end

  defp process(message, job) do
    case classify(message) do
      {:ok, _outcome} -> :ok
      {:error, _} = error when job.attempt < job.max_attempts -> error
      {:error, _} -> with {:ok, _} <- Moderation.finish(message, :error), do: :ok
    end
  rescue
    exception ->
      # finish/2 checks the revision so a concurrent edit keeps its own job.
      if job.attempt >= job.max_attempts, do: Moderation.finish(message, :error)
      reraise exception, __STACKTRACE__
  end

  defp classify(%Message{sender_is_admin: true} = message),
    do: Moderation.finish(message, :skipped)

  defp classify(%Message{kind: kind} = message) when is_map_key(@media_rules, kind) do
    if Policy.live_group?(message.group_jid) do
      {category, confidence, reason} = Map.fetch!(@media_rules, kind)

      verdict = %{
        "violation" => true,
        "standalone_violation" => kind in [:sound_sticker, :audio, :voice_note],
        "category" => category,
        "confidence" => confidence,
        "reason_pt" => reason
      }

      Moderation.apply_verdict(message, nil, verdict, "bot")
    else
      Moderation.finish(message, :skipped)
    end
  end

  defp classify(message) do
    case AIInput.review_reason(message.text) do
      nil -> classify_content(message)
      reason -> manual_review(message, reason)
    end
  end

  defp classify_content(message) do
    images = Moderation.list_media(message.id)

    cond do
      images != [] -> judge(message, images, nil)
      String.trim(message.text || "") == "" -> Moderation.finish(message, :skipped)
      true -> screen_text(message)
    end
  end

  defp screen_text(message) do
    with {:ok, screen} <- Screen.screen(message.text) do
      if Screen.flagged?(screen) do
        judge(message, [], screen)
      else
        Moderation.finish(message, :ok, screen: screen)
      end
    end
  end

  defp judge(message, images, screen) do
    context = Moderation.conversation_context(message)

    case Judge.judge(message.text, images, context) do
      {:ok, verdict} -> Moderation.apply_verdict(message, screen, verdict, "bot")
      {:error, {:invalid_verdict, _}} -> manual_review(message, "invalid_verdict")
      {:error, _} = error -> error
    end
  end

  defp manual_review(message, reason) do
    verdict = %{"category" => "none", "review_reason" => reason}
    Moderation.apply_verdict(message, nil, verdict, "bot")
  end
end
