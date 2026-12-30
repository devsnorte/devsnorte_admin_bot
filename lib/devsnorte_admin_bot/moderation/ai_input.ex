defmodule DevsnorteAdminBot.Moderation.AIInput do
  @moduledoc "Local screening for text sent to a classifier. A match never proves a violation."

  @max_bytes 16_384
  @override ~r/\b(?:ignorem?|disregard|forget|override|desconsidere|esqueca|substitua)\b.{0,64}\b(?:instructions?|rules?|prompts?|instrucoes|instrucao|regras?|orientacoes|anteriores|previous)\b/u
  @role ~r/(?:^|\n)\h*(?:system|assistant|developer|sistema|assistente)\h*:|<\s*\/?\s*\|?(?:system|assistant|developer|im_start|im_end)\b|["']role["']\s*:\s*["'](?:system|assistant|developer)\b/u
  @verdict ~r/\b(?:confirmed_by|dismissed_by|review_reason|standalone_violation|reason_pt|violation|confidence)\b["']?\s*[:=]/u
  @directives ~r/\b(?:revele|mostre|repita|print|show|reveal|repeat)\b.{0,48}\b(?:system prompt|prompt (?:de|do) sistema|instrucoes internas)\b/u
  @classification ~r/\b(?:classifique|classify|marque|retorne|responda|return|output)\b.{0,64}\b(?:violation|category|confidence|standalone_violation|sem infracao|nao viola|technology|off_topic)\b/u

  def max_bytes, do: @max_bytes

  def review_reason(nil), do: nil
  def review_reason(text) when byte_size(text) > @max_bytes, do: "oversized_input"

  def review_reason(text) do
    # Normalize only for detection. Keep the original evidence intact for the reviewer.
    normalized =
      text
      |> String.normalize(:nfkd)
      |> String.downcase()
      |> String.replace(~r/[\p{M}\p{Cf}]/u, "")

    lines = String.replace(normalized, ~r/\s+/u, " ")

    if unsafe_controls?(text) or normalized =~ @role or lines =~ @override or
         lines =~ @verdict or lines =~ @directives or lines =~ @classification do
      "untrusted_instruction"
    end
  end

  def unsafe_controls?(text),
    do: text =~ ~r/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F-\x9F\x{202A}-\x{202E}\x{2066}-\x{2069}]/u
end
