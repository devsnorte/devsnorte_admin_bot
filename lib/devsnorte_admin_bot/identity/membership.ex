defmodule DevsnorteAdminBot.Identity.Membership do
  import Ecto.Query
  alias DevsnorteAdminBot.Repo
  alias DevsnorteAdminBot.Moderation.Member

  def observe(member, group, alternate) do
    Repo.insert_all("memberships", [%{member_id: member.id, group_jid: group}],
      on_conflict: :nothing
    )

    for jid <- [member.jid | List.wrap(alternate)], is_binary(jid), jid != "" do
      Repo.insert_all("member_identities", [%{jid: jid, member_id: member.id}],
        on_conflict: :nothing
      )
    end

    :ok
  end

  def canonical(jid, alt) when is_binary(jid) do
    ids = Enum.filter([jid, alt], &is_binary/1)

    case Repo.all(
           from i in "member_identities",
             where: i.jid in ^ids,
             distinct: true,
             select: i.member_id
         ) do
      [id] -> Repo.get!(Member, id).jid
      _ -> jid
    end
  end

  def canonical(jid, _), do: jid

  def removed?(id, group) do
    query = from m in "memberships", where: m.member_id == ^id

    if Repo.exists?(from m in query, where: not is_nil(m.removed_at)) do
      Repo.exists?(from m in query, where: m.group_jid == ^group and not is_nil(m.removed_at))
    else
      Repo.exists?(from m in Member, where: m.id == ^id and m.status == :removed)
    end
  end

  def remove(action) do
    now = DateTime.utc_now(:second)

    Repo.insert_all(
      "memberships",
      [%{member_id: action.member_id, group_jid: action.group_jid, removed_at: now}],
      on_conflict: [set: [removed_at: now]],
      conflict_target: [:member_id, :group_jid]
    )

    {:ok, :removed}
  end
end
