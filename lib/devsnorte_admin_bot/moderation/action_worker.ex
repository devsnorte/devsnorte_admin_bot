defmodule DevsnorteAdminBot.Moderation.ActionWorker do
  @moduledoc """
  Carries out one enforcement action through the bridge. The infringement stands whatever
  happens here. With enforcement off the action is recorded as `:skipped` and nothing is sent.
  """
  use Oban.Worker, queue: :actions, max_attempts: 5

  alias DevsnorteAdminBot.Bridge
  alias DevsnorteAdminBot.Moderation.{Action, Member, Policy, StickerSpam, StrikeWarnings}
  alias DevsnorteAdminBot.Repo
  alias Ecto.Multi

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"action_id" => id}} = job) do
    action = Repo.get!(Action, id)

    cond do
      action.status != :pending -> :ok
      not enforce?(Policy.enforcement(), action) -> set_status(action, :skipped)
      true -> enforce(action, job)
    end
  end

  defp enforce(action, job) do
    member = Repo.get!(Member, action.member_id)

    case call_bridge(action, member) do
      :ok ->
        complete(action, member)

      {:error, {:http, 409, %{"error" => "ineligible_recipient"}}}
      when action.kind in [:warn_member, :warn_stickers] ->
        set_status(action, :skipped)

      {:error, reason} ->
        fail(action, job, reason)
    end
  end

  defp call_bridge(%Action{kind: :delete_message} = action, member),
    do: Bridge.delete_message(action.group_jid, member.jid, action.message_id)

  defp call_bridge(%Action{kind: :warn_stickers} = action, member),
    do:
      Bridge.warn_member(
        action.group_jid,
        member.jid,
        "stickers-" <> action.message_id,
        StickerSpam.text()
      )

  defp call_bridge(%Action{kind: :warn_member} = action, member),
    do: Bridge.warn_member(action.group_jid, member.jid, action.message_id, StrikeWarnings.text())

  defp call_bridge(%Action{kind: :remove_member} = action, member),
    do: Bridge.remove_member(action.group_jid, member.jid)

  defp complete(%Action{kind: :remove_member} = action, member) do
    Multi.new()
    |> Multi.update(:action, Ecto.Changeset.change(action, status: :done))
    |> Multi.update(
      :member,
      Ecto.Changeset.change(member, status: :removed, removed_at: DateTime.utc_now(:second))
    )
    |> Repo.transaction()
    |> case do
      {:ok, _changes} -> broadcast()
      {:error, _step, reason, _changes} -> {:error, reason}
    end
  end

  defp complete(action, _member), do: set_status(action, :done)

  defp fail(action, %Oban.Job{attempt: attempt, max_attempts: max}, reason) when attempt >= max,
    do: set_status(action, :failed, error: inspect(reason))

  defp fail(_action, _job, reason), do: {:error, reason}

  defp set_status(action, status, extra \\ []) do
    with {:ok, _action} <-
           action |> Ecto.Changeset.change([status: status] ++ extra) |> Repo.update(),
         do: broadcast()
  end

  defp broadcast do
    Phoenix.PubSub.broadcast(DevsnorteAdminBot.PubSub, "moderation", {:moderation, :changed})
  end

  defp enforce?(false, _action), do: false

  defp enforce?(mode, %Action{kind: :warn_stickers, group_jid: group}),
    do: mode in [true, :group_rules] and Policy.live_group?(group)

  defp enforce?(_mode, %Action{kind: :warn_member} = action),
    do: StrikeWarnings.eligible?(action.group_jid, action.member_id, action.message_id)

  defp enforce?(:group_rules, %Action{group_jid: group} = action) do
    Policy.live_group?(group) and enforce?(true, action)
  end

  defp enforce?(mode, %Action{kind: :delete_message, group_jid: group} = action) do
    case Repo.preload(action, :message).message do
      %{kind: kind, group_jid: ^group} when kind in [:sound_sticker, :voice_note, :audio] ->
        Policy.live_group?(group) and
          (mode in [true, :group_media] or (mode == :sound_stickers and kind == :sound_sticker))

      %{group_jid: ^group} ->
        mode == true

      _ ->
        false
    end
  end

  defp enforce?(mode, _action), do: mode == true
end
