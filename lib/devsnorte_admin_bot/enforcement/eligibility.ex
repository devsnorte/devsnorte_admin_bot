defmodule DevsnorteAdminBot.Enforcement.Eligibility do
  import Ecto.Query
  alias DevsnorteAdminBot.{Audit, Repo}
  alias DevsnorteAdminBot.Moderation.{Action, Infringement, Message, Policy}

  def valid?(%Action{source: :verdict} = action) do
    strike = action.infringement_id && Repo.get(Infringement, action.infringement_id)
    message = action.message_id && Repo.get(Message, action.message_id)

    match?(%Infringement{voided_at: nil}, strike) and not is_nil(message) and
      strike.member_id == action.member_id and strike.message_id == message.id and
      message.member_id == action.member_id and message.group_jid == action.group_jid and
      (action.kind != :remove_member or strike.category == :bet or
         count(action) >= Policy.strike_limit())
  end

  def valid?(_), do: true

  defp count(action) do
    cutoff = DateTime.add(DateTime.utc_now(:second), -Policy.strike_window_days(), :day)

    Repo.aggregate(
      from(i in Infringement,
        join: m in Message,
        on: i.message_id == m.id and m.member_id == i.member_id,
        where:
          i.member_id == ^action.member_id and m.group_jid == ^action.group_jid and
            is_nil(i.voided_at) and i.inserted_at >= ^cutoff
      ),
      :count
    )
  end

  # Called inside the transaction that voids a strike. Removal can depend on an earlier strike.
  def reconcile(strike, actor) do
    actions =
      Repo.all(
        from a in Action,
          where:
            a.member_id == ^strike.member_id and a.source == :verdict and
              (a.infringement_id == ^strike.id or a.kind == :remove_member) and
              a.status in [:pending, :failed, :executing, :done]
      )

    for action <- actions, not valid?(action) do
      if action.status in [:pending, :failed] do
        Repo.update!(Ecto.Changeset.change(action, status: :cancelled))
        Audit.record(actor, "action.cancelled", action.id)
      else
        Audit.record(actor, "action.repair_required", action.id)
      end
    end

    :ok
  end
end
