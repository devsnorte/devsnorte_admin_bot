defmodule DevsnorteAdminBot.Rankings do
  @moduledoc "Participation scores computed from each group's moderated message history."
  import Ecto.Query

  alias DevsnorteAdminBot.Identity.Membership
  alias DevsnorteAdminBot.Moderation.{Member, Message, Policy}
  alias DevsnorteAdminBot.Repo

  @utc_offset_hours -3
  @topic_scoring_week ~D[2026-12-07]

  def groups do
    observed =
      Repo.all(from m in Message, select: m.group_jid, distinct: true, order_by: m.group_jid)

    [Policy.live_group_jid() | observed] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.uniq()
  end

  def local_date(now), do: now |> DateTime.add(@utc_offset_hours, :hour) |> DateTime.to_date()
  def week_start(now), do: now |> local_date() |> Date.beginning_of_week()

  def day_start(date),
    do: date |> DateTime.new!(~T[00:00:00]) |> DateTime.add(-@utc_offset_hours, :hour)

  def top(group, now \\ DateTime.utc_now(:second)) when is_binary(group) do
    between(group, day_start(week_start(now)), now) |> scored(group, 10)
  end

  # ponytail: scans the group's whole history on every request. If that gets slow,
  # store weekly totals per member and add them up.
  def all_time(group, now \\ DateTime.utc_now(:second)) when is_binary(group) do
    eligible_messages(group) |> where([m], m.sent_at <= ^now) |> scored(group, 10)
  end

  def yesterday_top_five(group, posting_date) do
    start = day_start(Date.add(posting_date, -1))
    finish = DateTime.add(day_start(posting_date), -1, :second)
    between(group, start, finish) |> scored(group, 5) |> for_members()
  end

  @doc "The rows members may see: positive totals only, under a name that is safe to show."
  def for_members(rows),
    do: for(row <- rows, row.score > 0, do: %{row | name: public_name(row)})

  def eligible_messages(group) do
    from m in Message,
      where: m.group_jid == ^group and not m.awaiting_original,
      where: m.kind not in [:voice_note, :sound_sticker, :audio, :group_status],
      where: m.status == :ok or (m.sender_is_admin == true and m.status == :skipped),
      # The content cleanup erases text but keeps the topic. The classifier only sets one
      # on messages with text (older rows were marked :legacy), so those keep their points.
      where:
        m.kind != :text or not is_nil(m.ranking_topic) or
          fragment("trim(coalesce(?, ''), char(9,10,13,32)) != ''", m.text)
  end

  defp between(group, start, finish) do
    from m in eligible_messages(group), where: m.sent_at >= ^start and m.sent_at <= ^finish
  end

  defp scored(messages, group, limit) do
    # Topic weights apply from the Belém week in which they took effect.
    live? = Policy.live_group?(group)
    cutoff = day_start(@topic_scoring_week)

    totals =
      from m in messages,
        where: m.member_id not in subquery(Membership.gone(group)),
        group_by: m.member_id,
        select: %{
          member_id: m.member_id,
          score:
            type(
              sum(
                fragment(
                  "CASE ? WHEN 'technology' THEN CASE WHEN ? THEN 3 ELSE 2 END WHEN 'community' THEN 1 WHEN 'off_topic' THEN -1 ELSE CASE WHEN ? THEN 0 ELSE 1 END END",
                  m.ranking_topic,
                  ^live? and m.sent_at >= ^cutoff,
                  ^live? and m.sent_at >= ^cutoff
                )
              ),
              :integer
            )
        }

    Repo.all(
      from t in subquery(totals),
        join: member in Member,
        on: member.id == t.member_id,
        order_by: [desc: t.score, asc: member.id],
        limit: ^limit,
        select: %{
          place: over(rank(), order_by: [desc: t.score]),
          member_id: member.id,
          name: member.name,
          score: t.score
        }
    )
  end

  def name(%{name: name, member_id: id}) do
    case String.trim(name || "") do
      "" -> "Participante ##{id}"
      display -> display
    end
  end

  defp public_name(row) do
    raw = row.name || ""

    if String.contains?(raw, "@") or String.length(String.replace(raw, ~r/\D/u, "")) >= 7 do
      "Participante ##{row.member_id}"
    else
      clean = raw |> String.replace(~r/[^\p{L}\p{M}\p{N}'’-]+/u, " ") |> String.trim()
      # Limit codepoints so even a single long grapheme can't exceed the bridge payload.
      clean = clean |> String.to_charlist() |> Enum.take(45) |> List.to_string() |> String.trim()
      name(%{row | name: clean})
    end
  end
end
