defmodule DevsnorteAdminBot.Moderation.StickerSpam do
  @moduledoc """
  Frequency is checked once on original delivery, independently of image moderation.
  The ingest transaction serializes the count and action. Only a delivered warning
  can turn a later burst into a removal.
  """
  import Ecto.Query
  alias DevsnorteAdminBot.Moderation.{Action, Message, Policy}
  alias DevsnorteAdminBot.Repo

  @window 60
  @warning_days 90

  def text do
    "Olá! No Devs Norte, envie no máximo duas figurinhas por minuto. " <>
      "Se repetir o spam em outra sequência nos próximos #{@warning_days} dias, você será removido do grupo."
  end

  def action(%Message{kind: :sticker, sender_is_admin: false} = message) do
    if Policy.live_group?(message.group_jid) and Policy.enforcement() in [true, :group_rules] do
      stickers =
        from m in Message,
          where: m.member_id == ^message.member_id and m.group_jid == ^message.group_jid,
          where: m.kind == :sticker and m.sender_is_admin == false and not m.awaiting_original,
          where: m.sent_at <= ^message.sent_at,
          order_by: [desc: m.sent_at],
          select: m.sent_at

      start = DateTime.add(message.sent_at, -@window)
      recent = Repo.all(from m in stickers, where: m.sent_at > ^start, limit: 3)

      if length(recent) == 3, do: check_warning(message, stickers, List.last(recent))
    end
  end

  def action(_message), do: nil

  defp check_warning(message, stickers, first) do
    cutoff = DateTime.add(DateTime.utc_now(:second), -@warning_days, :day)

    warning =
      Repo.one(
        from a in Action,
          where: a.group_jid == ^message.group_jid and a.member_id == ^message.member_id,
          where: a.kind == :warn_stickers,
          where: a.status == :pending or (a.status == :done and a.updated_at >= ^cutoff),
          order_by: [desc: a.id],
          limit: 1
      )

    case warning do
      nil ->
        :warn_stickers

      %{status: :pending} ->
        nil

      %{updated_at: delivered} ->
        if DateTime.after?(first, delivered) and new_sequence?(stickers, delivered),
          do: :remove_member
    end
  end

  # Require a full quiet minute after the warning, even in a long continuous flood.
  defp new_sequence?(stickers, delivered) do
    times = Repo.all(from m in stickers, where: m.sent_at > ^delivered)

    (times ++ [delivered])
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.any?(fn [later, earlier] -> DateTime.diff(later, earlier) >= @window end)
  end
end
