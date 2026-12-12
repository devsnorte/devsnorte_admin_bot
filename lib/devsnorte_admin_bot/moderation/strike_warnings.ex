defmodule DevsnorteAdminBot.Moderation.StrikeWarnings do
  @moduledoc """
  Private warnings for active Devs Norte members one strike below the removal threshold.
  The rollout job and new strikes share the same eligibility and delivery record.
  """
  use Oban.Worker, queue: :actions, max_attempts: 5

  import Ecto.Query
  alias DevsnorteAdminBot.Moderation.{Action, ActionWorker, Infringement, Member, Message, Policy}
  alias DevsnorteAdminBot.Repo

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    group = Policy.live_group_jid()

    if enabled?(group) do
      Repo.transaction(
        fn ->
          Enum.each(Repo.all(candidates(group)), fn strike ->
            enqueue(group, strike.member_id, strike.message_id, "bot")
          end)
        end,
        mode: :immediate
      )
      |> case do
        {:ok, :ok} -> :ok
        {:error, reason} -> {:error, reason}
      end
    else
      :ok
    end
  end

  # Called inside the same immediate transaction that records the new strike.
  def after_verdict(:strike, message, actor) do
    if eligible?(message.group_jid, message.member_id, message.id) do
      enqueue(message.group_jid, message.member_id, message.id, actor)
    end

    {:ok, :checked}
  end

  def after_verdict(_outcome, _message, _actor), do: {:ok, :skipped}

  def eligible?(group, member_id, message_id) do
    enabled?(group) and
      Repo.exists?(from i in candidates(group, member_id), where: i.message_id == ^message_id)
  end

  defp enabled?(group),
    do: Policy.enforcement() in [true, :group_media, :group_rules] and Policy.live_group?(group)

  def text do
    limit = Policy.strike_limit()

    "Olá! Aqui é a moderação do Devs Norte. Você tem #{limit - 1} infrações ativas nos últimos #{Policy.strike_window_days()} dias. " <>
      "Com mais uma infração, você pode ser removido do grupo. Se tiver dúvidas ou achar que houve um engano, fale com a moderação."
  end

  defp candidates(group, member_id \\ nil) do
    cutoff = DateTime.add(DateTime.utc_now(:second), -Policy.strike_window_days(), :day)
    threshold = Policy.strike_limit() - 1

    removals =
      from a in Action,
        where:
          a.group_jid == ^group and a.kind == :remove_member and
            a.status in [:pending, :executing],
        select: a.member_id

    removed =
      from ms in "memberships",
        where: ms.group_jid == ^group and not is_nil(ms.removed_at),
        select: ms.member_id

    tracked = from ms in "memberships", select: ms.member_id

    active =
      from i in Infringement,
        join: m in Message,
        on: m.id == i.message_id and m.member_id == i.member_id,
        join: member in Member,
        on: member.id == i.member_id,
        where: m.group_jid == ^group and is_nil(i.voided_at) and i.inserted_at >= ^cutoff,
        where:
          (member.status == :active or member.id in subquery(tracked)) and
            member.id not in subquery(removed) and member.id not in subquery(removals)

    active = if member_id, do: where(active, [i], i.member_id == ^member_id), else: active

    latest =
      from i in active,
        group_by: i.member_id,
        having: count(i.id) == ^threshold,
        select: max(i.id)

    from i in Infringement,
      where: i.id in subquery(latest),
      select: map(i, [:member_id, :message_id])
  end

  defp enqueue(group, member_id, message_id, actor) do
    now = DateTime.utc_now(:second)

    attrs = %{
      kind: :warn_member,
      source: :verdict,
      infringement_id:
        Repo.one!(from i in Infringement, where: i.message_id == ^message_id, select: i.id),
      status: :pending,
      group_jid: group,
      member_id: member_id,
      message_id: message_id,
      created_by: actor,
      inserted_at: now,
      updated_at: now
    }

    case Repo.insert_all(Action, [attrs], on_conflict: :nothing, returning: [:id]) do
      {1, [action]} -> Oban.insert!(ActionWorker.new(%{action_id: action.id}))
      {0, []} -> :already_queued
    end
  end
end
