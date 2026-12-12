defmodule DevsnorteAdminBot.Moderation.ModerateWorker do
  @moduledoc """
  Classifies one message: Jev screens, Claude judges only what Jev flags, `Policy` decides.
  A message with images (an image, sticker, or frames of an animated one) skips Jev, which has
  no image support yet, and goes straight to the judge; its `screen` stays nil.
  A Jev/Claude failure never punishes and never marks the message ok: it retries, and only
  on the final attempt marks the message `:error`. The same holds for a raised exception: on
  the final attempt the message is marked `:error` before the exception is re-raised, so it is
  never left `:pending` forever.
  """
  use Oban.Worker, queue: :moderation, max_attempts: 10

  alias DevsnorteAdminBot.Moderation
  alias DevsnorteAdminBot.Moderation.{Judge, Message, Policy, Screen}
  alias DevsnorteAdminBot.Repo

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"message_id" => id}} = job) do
    process(Repo.get!(Message, id), job)
  end

  defp process(%Message{status: status}, _job) when status != :pending, do: :ok

  defp process(message, job) do
    classify_pending(message, job)
  rescue
    exception ->
      # finish/3 is compare-and-set on the classified message, so an edit that landed
      # meanwhile (with its own fresh job) is not clobbered.
      if job.attempt >= job.max_attempts, do: Moderation.finish(message, :error)
      reraise exception, __STACKTRACE__
  end

  defp classify_pending(%Message{sender_is_admin: true} = message, _job),
    do: finish(message, :skipped)

  defp classify_pending(%Message{kind: kind} = message, job)
       when kind in [:sound_sticker, :voice_note, :audio, :group_status, :pdf] do
    if Policy.live_group?(message.group_jid) do
      verdict = %{
        "violation" => true,
        "category" => if(kind == :pdf, do: "piracy", else: Atom.to_string(kind)),
        "confidence" => if(kind == :pdf, do: "low", else: "high"),
        "reason_pt" => media_reason(kind)
      }

      case Moderation.apply_verdict(message, nil, verdict, "bot") do
        {:ok, _outcome} -> :ok
        {:error, reason} -> fail(message, job, reason)
      end
    else
      finish(message, :skipped)
    end
  end

  defp classify_pending(message, job), do: route(message, Moderation.list_media(message.id), job)

  defp media_reason(:sound_sticker), do: "Figurinha com som no grupo."

  defp media_reason(:group_status),
    do: "Status no grupo. Verifique se houve autorização dos admins."

  defp media_reason(:pdf),
    do: "PDF sem legenda. Confira se o material é gratuito e a distribuição é autorizada."

  defp media_reason(:audio), do: "Arquivo de áudio no grupo."
  defp media_reason(:voice_note), do: "Mensagem de voz no grupo."

  defp route(message, [], job) do
    if blank?(message.text), do: finish(message, :skipped), else: classify(message, job)
  end

  defp route(message, images, job) do
    with {:ok, verdict} <- judge(message, images),
         {:ok, _result} <- Moderation.apply_verdict(message, nil, verdict, "bot") do
      :ok
    else
      {:error, reason} -> fail(message, job, reason)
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
      with {:ok, verdict} <- judge(message, []) do
        Moderation.apply_verdict(message, screen, verdict, "bot")
      end
    else
      Moderation.finish(message, :ok, screen: screen)
    end
  end

  defp judge(message, images) do
    Judge.judge(message.text, images, Moderation.conversation_context(message))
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
