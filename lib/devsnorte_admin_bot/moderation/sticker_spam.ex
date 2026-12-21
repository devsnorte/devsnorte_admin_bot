defmodule DevsnorteAdminBot.Moderation.StickerSpam do
  @moduledoc """
  Check the third consecutive silent sticker once, inside the original ingest
  transaction. Image moderation and the sound-sticker strike rule run separately.
  """
  import Ecto.Query
  alias DevsnorteAdminBot.Moderation.{Action, Message, Policy}
  alias DevsnorteAdminBot.Repo

  @pause_minutes 10
  @warning_days 90

  def text do
    "Olá! No Devs Norte, envie no máximo duas figurinhas seguidas. " <>
      "A sequência termina quando você envia outro tipo de mensagem no grupo ou passa #{@pause_minutes} minutos sem enviar figurinhas. " <>
      "Se repetir o spam em outra sequência nos próximos #{@warning_days} dias, você pode ser removido do grupo."
  end

  def action(%Message{kind: :sticker, sender_is_admin: false} = message) do
    if Policy.live_group?(message.group_jid) and Policy.enforcement() in [true, :group_rules] do
      # WhatsApp timestamps have second precision. Break ties by SQLite insertion
      # order, since WhatsApp message IDs are not chronological.
      previous =
        Repo.all(
          from m in Message,
            where: m.member_id == ^message.member_id and m.group_jid == ^message.group_jid,
            where:
              m.id != ^message.id and m.sent_at <= ^message.sent_at and not m.awaiting_original,
            order_by: [desc: m.sent_at, desc: fragment("rowid")],
            limit: 3,
            select: {m.kind, m.sender_is_admin, m.sent_at}
        )

      case consecutive(previous, message.sent_at) do
        [{false, _}, {false, first}] -> check_warning(message, first)
        _ -> nil
      end
    end
  end

  def action(_message), do: nil

  # Compare adjacent posts so every sticker restarts the inactivity timer.
  defp consecutive([{:sticker, admin, at} | rest], later) do
    if DateTime.diff(later, at, :second) < @pause_minutes * 60 do
      [{admin, at} | consecutive(rest, at)]
    else
      []
    end
  end

  defp consecutive(_, _), do: []

  defp check_warning(message, first) do
    cutoff = DateTime.add(message.sent_at, -@warning_days, :day)

    warning =
      Repo.one(
        from a in Action,
          where: a.group_jid == ^message.group_jid and a.member_id == ^message.member_id,
          where: a.kind == :warn_stickers,
          where:
            a.status in [:pending, :executing] or (a.status == :done and a.updated_at > ^cutoff),
          order_by: [desc: a.id],
          limit: 1
      )

    case warning do
      nil ->
        :warn_stickers

      %{status: status} when status in [:pending, :executing] ->
        nil

      %{updated_at: delivered} ->
        if Policy.auto_ban?() and DateTime.after?(first, delivered), do: :remove_member
    end
  end
end
