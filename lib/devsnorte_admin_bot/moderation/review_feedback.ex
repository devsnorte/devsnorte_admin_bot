defmodule DevsnorteAdminBot.Moderation.ReviewFeedback do
  @moduledoc "Local checks that can only send a proposed automatic penalty to human review."
  import Ecto.Query

  alias DevsnorteAdminBot.Moderation.{Infringement, Message, Screen}
  alias DevsnorteAdminBot.{Appeal, Repo}

  @insult ~r/\b(?:insult\p{L}*|xing\p{L}*|ofens\p{L}*|pejorativ[ao]s?|palavrão|palavrões|depreciativ[ao]s?|ataque pessoal)\b/iu
  @serious ~r/\b(?:ameaç\p{L}*|discrimin\p{L}*|racis\p{L}*|assédio|sexual|intimid\p{L}*|violên\p{L}*|homof\p{L}*|xenof\p{L}*|sexista|ódio)\b/iu
  @uncertain ~r/\b(?:parece|aparenta|talvez|possível|possivelmente|provavelmente|pode ser|sugere|ambígu[ao]|não fica claro|falta contexto|sem contexto|contexto insuficiente)\b/iu
  @promotion ~r/\b(?:divulga|promove|incentiva|convida|anuncia|oferece|estimula|recomenda|publiciza|compartilha (?:um )?link)\b/iu
  @contexts [
    {"humor", "Brincadeira ou ironia",
     ~r/\b(?:brincadeira|piada|zoeira|ironia|sarcasmo|humor|deboche|tom jocoso|meme)\b/iu},
    {"quote", "Citação, relato ou denúncia",
     ~r/\b(?:citação|cita|citou|relato|relata|reproduz|denúncia|denuncia|transcrição)\b/iu},
    {"technical", "Discussão técnica",
     ~r/\b(?:técnic[ao]s?|tecnologia|programação|código(?! de conduta)|software)\b/iu},
    {"news", "Notícia ou comentário sobre o assunto",
     ~r/\b(?:notícia|reportagem|manchete|jornalismo|regulação|tributação|impostos?|economia|loteria)\b/iu}
  ]

  @labels Map.new(@contexts, fn {id, label, _} -> {id, label} end)
  def context_options, do: for({id, label, _} <- @contexts, do: {label, id})
  def context_label(id), do: Map.get(@labels, id)
  def valid_context?(id), do: Map.has_key?(@labels, id)

  def reason(message, verdict, screen \\ nil)
  def reason(%Message{sender_is_admin: nil}, _, _), do: "admin_status_unknown"

  def reason(message, %{"category" => category, "reason_pt" => reason}, screen)
      when category in ~w(bet conduct piracy political) and is_binary(reason) do
    contexts = for {id, _, pattern} <- @contexts, reason =~ pattern, do: {id, pattern}
    insult? = category == "conduct" and insult_only?(reason)

    cond do
      is_map(screen) and not Screen.supports?(screen, category) ->
        "screen_mismatch"

      category == "bet" and not promotion?(reason) ->
        "bet_without_promotion"

      category == "conduct" and unclear_target?(message, insult?) ->
        "unclear_target"

      String.trim(reason) == "" or reason =~ @uncertain ->
        "unclear_reason"

      contexts == [] and not insult? ->
        nil

      true ->
        compare(cleared_reasons(message, category), contexts, insult?)
    end
  end

  def reason(_, _, _), do: nil

  # A WhatsApp mention can identify the person being answered without identifying the target.
  defp unclear_target?(%Message{kind: :text, text: text}, insult?) do
    words = (text || "") |> String.replace(~r/@\d+/, "") |> String.trim()
    not String.match?(words, ~r/\p{L}/u) or (insult? and not String.match?(words, ~r/\s/u))
  end

  defp unclear_target?(_, _), do: false

  defp promotion?(reason) do
    reason =~ @promotion and
      not (reason =~
             ~r/\b(?:não|nunca|sem (?:evidência|incentivo|divulgação|promoção)|notícia|reportagem|denúncia)\b/iu)
  end

  def insult_only?(reason), do: reason =~ @insult and not (reason =~ @serious)

  defp compare(reasons, contexts, insult?) do
    cond do
      Enum.any?(reasons, fn {reason, tag} ->
        Enum.any?(contexts, fn {id, pattern} -> tag == id or reason =~ pattern end)
      end) ->
        "similar_correction"

      # Insults are a broad category. Require repeated corrections before widening review.
      insult? and Enum.count(reasons, fn {reason, _} -> insult_only?(reason) end) >= 3 ->
        "repeated_insult_corrections"

      true ->
        nil
    end
  end

  defp cleared_reasons(message, category) do
    since = DateTime.add(message.sent_at, -7, :day)

    # An accepted appeal contributes only its optional label. Never read the free text here.
    Repo.all(
      from m in Message,
        left_join: i in Infringement,
        on: i.message_id == m.id,
        left_join: a in Appeal,
        on: a.infringement_id == i.id and a.decision == "void",
        where: m.group_jid == ^message.group_jid and m.kind == ^message.kind,
        where: m.sent_at >= ^since and m.sent_at < ^message.sent_at,
        where: fragment("json_extract(?, '$.category')", m.verdict) == ^category,
        where:
          (m.status == :ok and m.updated_at <= ^message.sent_at and
             fragment("json_extract(?, '$.dismissed_by') IS NOT NULL", m.verdict)) or
            i.voided_at <= ^message.sent_at,
        select:
          {fragment("CAST(coalesce(json_extract(?, '$.reason_pt'), '') AS TEXT)", m.verdict),
           a.context}
    )
  end
end
