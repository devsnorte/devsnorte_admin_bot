defmodule DevsnorteAdminBot.Rankings do
  @moduledoc "Participation scores computed from each group's moderated message history."
  import Ecto.Query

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
    scored(group, day_start(week_start(now)), now, 10)
  end

  def yesterday_top_five(group, posting_date) do
    start = day_start(Date.add(posting_date, -1))
    finish = DateTime.add(day_start(posting_date), -1, :second)
    scored(group, start, finish, 5) |> Enum.filter(&(&1.score > 0))
  end

  def eligible_messages(group) do
    from m in Message,
      where: m.group_jid == ^group and not m.awaiting_original,
      where: m.kind not in [:voice_note, :sound_sticker, :audio, :group_status],
      where: m.status == :ok or (m.sender_is_admin == true and m.status == :skipped),
      where: m.kind != :text or fragment("trim(coalesce(?, ''), char(9,10,13,32)) != ''", m.text)
  end

  defp scored(group, start, finish, limit) do
    # Weekly and daily periods both begin at midnight in Belém.
    {technology, unclassified} =
      if Policy.live_group?(group) and not DateTime.before?(start, day_start(@topic_scoring_week)),
        do: {3, 0},
        else: {2, 1}

    totals =
      from m in eligible_messages(group),
        where: m.sent_at >= ^start and m.sent_at <= ^finish,
        group_by: m.member_id,
        select: %{
          member_id: m.member_id,
          score:
            type(
              sum(
                fragment(
                  "CASE ? WHEN 'technology' THEN ? WHEN 'community' THEN 1 WHEN 'off_topic' THEN -1 ELSE ? END",
                  m.ranking_topic,
                  ^technology,
                  ^unclassified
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
end
