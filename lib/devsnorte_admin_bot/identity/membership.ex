defmodule DevsnorteAdminBot.Identity.Membership do
  import Ecto.Query
  alias DevsnorteAdminBot.Repo
  alias DevsnorteAdminBot.Moderation.{Member, Message}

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

  @doc "Whether one of these identities posted in the group and was not removed since."
  def member?(jids, group) do
    known = from i in "member_identities", where: i.jid in ^jids, select: i.member_id

    Repo.exists?(
      from m in Message,
        join: p in Member,
        on: p.id == m.member_id,
        where: m.group_jid == ^group and (p.jid in ^jids or p.id in subquery(known)),
        where: p.id not in subquery(gone(group))
    )
  end

  @doc "Query for the ids of members the bot removed from the group who have not come back."
  def gone(group) do
    from s in "memberships",
      where: s.group_jid == ^group and not is_nil(s.removed_at),
      select: s.member_id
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

  @doc """
  Clears a removal when the member sends something to that group after it: an admin added
  them back. A message sent before the removal but delivered late changes nothing.
  """
  def restore(member, group, sent_at) do
    removal =
      from s in "memberships",
        where: s.member_id == ^member.id and s.group_jid == ^group,
        # datetime() because stored removal times come in two text formats.
        where: fragment("datetime(?) < datetime(?)", s.removed_at, ^sent_at)

    with {1, _} <- Repo.update_all(removal, set: [removed_at: nil]) do
      Repo.update_all(from(m in Member, where: m.id == ^member.id),
        set: [status: :active, removed_at: nil]
      )
    end

    :ok
  end
end
