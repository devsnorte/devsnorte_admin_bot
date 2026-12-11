defmodule DevsnorteAdminBot.Rankings do
  @moduledoc "Weekly participation scores computed from each group's moderated message history."
  import Ecto.Query

  alias DevsnorteAdminBot.Moderation.{Member, Message, Policy}
  alias DevsnorteAdminBot.Repo

  @utc_offset_hours -3

  def groups do
    observed =
      Repo.all(from m in Message, select: m.group_jid, distinct: true, order_by: m.group_jid)

    [Policy.live_group_jid() | observed] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.uniq()
  end

  def week_start(now) do
    now
    |> DateTime.add(@utc_offset_hours, :hour)
    |> DateTime.to_date()
    |> Date.beginning_of_week()
  end

  def week_boundary(date),
    do: date |> DateTime.new!(~T[00:00:00]) |> DateTime.add(-@utc_offset_hours, :hour)

  def top(group, now \\ DateTime.utc_now(:second)) when is_binary(group) do
    start = week_boundary(week_start(now))

    Repo.all(
      from m in Message,
        join: member in Member,
        on: member.id == m.member_id,
        where: m.group_jid == ^group and m.sent_at >= ^start and m.sent_at <= ^now,
        where: not m.awaiting_original and m.kind not in [:voice_note, :sound_sticker],
        where: m.status == :ok or (m.sender_is_admin == true and m.status == :skipped),
        where:
          m.kind != :text or fragment("trim(coalesce(?, ''), char(9,10,13,32)) != ''", m.text),
        group_by: [member.id, member.name],
        order_by: [desc: count(), asc: member.id],
        limit: 10,
        select: %{
          place: over(rank(), order_by: [desc: count()]),
          member_id: member.id,
          name: member.name,
          score: count()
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
