defmodule DevsnorteAdminBot.Moderation.ReviewFeedback do
  @moduledoc "Local checks that can only send a proposed automatic penalty to human review."
  import Ecto.Query

  alias DevsnorteAdminBot.Moderation.{Infringement, Message}
  alias DevsnorteAdminBot.Repo

  @insult ~r/\b(?:insult\p{L}*|xing\p{L}*|ofens\p{L}*|pejorativ[ao]s?|palavrão|palavrões|depreciativ[ao]s?|ataque pessoal)\b/iu
  @serious ~r/\b(?:ameaç\p{L}*|discrimin\p{L}*|racis\p{L}*|assédio|sexual|intimid\p{L}*|violên\p{L}*|homof\p{L}*|xenof\p{L}*|sexista|ódio)\b/iu
  @uncertain ~r/\b(?:parece|aparenta|talvez|possível|possivelmente|provavelmente|pode ser|sugere|ambígu[ao]|não fica claro|falta contexto|contexto insuficiente)\b/iu
  @contexts [
    ~r/\b(?:brincadeira|piada|zoeira|ironia|sarcasmo|humor|deboche|tom jocoso)\b/iu,
    ~r/\b(?:citação|cita|citou|relato|relata|reproduz|denúncia|denuncia|transcrição)\b/iu,
    ~r/\b(?:técnic[ao]s?|tecnologia|programação|código(?! de conduta)|software)\b/iu,
    ~r/\b(?:notícia|reportagem|manchete|jornalismo|regulação|tributação|impostos?|economia)\b/iu
  ]

  def reason(%Message{sender_is_admin: nil}, _), do: "admin_status_unknown"

  def reason(message, %{"category" => category, "reason_pt" => reason})
      when category in ~w(bet conduct piracy political) and is_binary(reason) do
    contexts = Enum.filter(@contexts, &Regex.match?(&1, reason))
    insult? = category == "conduct" and insult_only?(reason)

    cond do
      String.trim(reason) == "" or reason =~ @uncertain -> "unclear_reason"
      contexts == [] and not insult? -> nil
      true -> compare(cleared_reasons(message, category), contexts, insult?)
    end
  end

  def reason(_, _), do: nil

  defp insult_only?(reason), do: reason =~ @insult and not (reason =~ @serious)

  defp compare(reasons, contexts, insult?) do
    cond do
      Enum.any?(reasons, fn reason -> Enum.any?(contexts, &Regex.match?(&1, reason)) end) ->
        "similar_correction"

      # Insults are a broad category. Require repeated corrections before widening review.
      insult? and Enum.count(reasons, &insult_only?/1) >= 3 ->
        "repeated_insult_corrections"

      true ->
        nil
    end
  end

  defp cleared_reasons(message, category) do
    since = DateTime.add(message.sent_at, -7, :day)

    # Only the original model rationale is compared. A member's appeal is never evidence here.
    query =
      from m in Message,
        left_join: i in Infringement,
        on: i.message_id == m.id,
        where: m.group_jid == ^message.group_jid and m.kind == ^message.kind,
        where: m.sent_at >= ^since and m.sent_at < ^message.sent_at,
        where: fragment("json_extract(?, '$.category')", m.verdict) == ^category,
        where:
          (m.status == :ok and m.updated_at <= ^message.sent_at and
             fragment("json_extract(?, '$.dismissed_by') IS NOT NULL", m.verdict)) or
            i.voided_at <= ^message.sent_at,
        select: fragment("json_extract(?, '$.reason_pt')", m.verdict)

    query |> Repo.all() |> Enum.filter(&is_binary/1)
  end
end
