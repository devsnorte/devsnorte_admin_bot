defmodule DevsnorteAdminBot.Moderation.ActionWorker do
  @moduledoc """
  Carries out one enforcement action through the bridge. The infringement stands whatever
  happens here. With enforcement off the action is recorded as `:skipped` and nothing is sent.
  """
  use Oban.Worker, queue: :actions, max_attempts: 5

  alias DevsnorteAdminBot.Bridge
  alias DevsnorteAdminBot.Moderation.{Action, Member, Policy, StickerSpam, StrikeWarnings}
  alias DevsnorteAdminBot.Repo
  import Ecto.Query, only: [from: 2]
  alias Ecto.Multi
  alias DevsnorteAdminBot.{Audit, Enforcement.Eligibility, Identity.Membership}

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"action_id" => id}} = job) do
    {:ok, result} =
      Repo.transaction(
        fn ->
          action = Repo.get!(Action, id)

          stale =
            action.status == :executing and
              DateTime.diff(DateTime.utc_now(), action.updated_at) > 120

          cond do
            action.status == :executing and not stale ->
              {:snooze, 125}

            action.status != :pending and not stale ->
              :ok

            not Eligibility.valid?(action) ->
              set_status(action, :cancelled)

            not enforce?(Policy.enforcement(), action) ->
              set_status(action, :skipped)

            true ->
              {1, _} =
                Repo.update_all(from(a in Action, where: a.id == ^action.id),
                  set: [status: :executing, updated_at: DateTime.utc_now(:second)]
                )

              {:send, %{action | status: :executing}}
          end
        end,
        mode: :immediate
      )

    case result do
      {:send, action} -> enforce(action, job)
      other -> other
    end
  end

  defp enforce(action, job) do
    member = Repo.get!(Member, action.member_id)

    case if(Eligibility.valid?(action), do: call_bridge(action, member), else: :cancelled) do
      :cancelled ->
        set_status(action, :cancelled)

      :ok ->
        complete(action, member)

      {:error, {:http, 409, %{"error" => "ineligible_recipient"}}}
      when action.kind in [:warn_member, :warn_stickers] ->
        set_status(action, :skipped)

      {:error, reason} ->
        fail(action, job, reason)
    end
  end

  defp call_bridge(%Action{kind: :delete_message} = action, member) do
    message = Repo.get!(DevsnorteAdminBot.Moderation.Message, action.message_id)

    Bridge.delete_message(
      action.group_jid,
      message.sender_jid || member.jid,
      action.message_id,
      action.id
    )
  end

  defp call_bridge(%Action{kind: :warn_stickers} = action, member),
    do:
      Bridge.warn_member(
        action.group_jid,
        member.jid,
        "stickers-" <> action.message_id,
        StickerSpam.text(),
        action.id
      )

  defp call_bridge(%Action{kind: :warn_member} = action, member),
    do:
      Bridge.warn_member(
        action.group_jid,
        member.jid,
        action.message_id,
        StrikeWarnings.text(),
        action.id
      )

  defp call_bridge(%Action{kind: :remove_member} = action, member),
    do: Bridge.remove_member(action.group_jid, member.jid, action.id)

  defp complete(%Action{kind: :remove_member} = action, member) do
    Multi.new()
    |> Multi.run(:membership, fn _, _ -> Membership.remove(action) end)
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
    do: set_status(action, :failed, error: safe_error(reason))

  defp fail(action, _job, reason) do
    if Eligibility.valid?(action) do
      set_status(action, :pending)
      {:error, safe_error(reason)}
    else
      set_status(action, :cancelled)
    end
  end

  defp safe_error({:http, status, _}), do: "HTTP #{status}"
  defp safe_error(_), do: "Bridge indisponível"

  defp set_status(action, status, extra \\ []) do
    if status == :cancelled, do: Audit.record("system", "action.cancelled", action.id)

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

  # A removal may have been queued before the pause, or retried during it.
  defp enforce?(true, %Action{kind: :remove_member, source: source}),
    do: source == :manual or Policy.auto_ban?()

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
