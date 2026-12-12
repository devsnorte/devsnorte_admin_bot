defmodule DevsnorteAdminBot.Privacy.Retention do
  @moduledoc "Read-only inventory. No message, appeal or evidence is deleted."
  import Ecto.Query
  alias DevsnorteAdminBot.{Appeal, Repo}
  alias DevsnorteAdminBot.Moderation.{Action, Infringement, Message, MessageMedia}

  def preview do
    now = DateTime.utc_now(:second)
    open = from a in Appeal, where: is_nil(a.decision), select: a.infringement_id

    protected =
      from i in Infringement,
        where: i.id in subquery(open) and not is_nil(i.message_id),
        select: i.message_id

    pending =
      from a in Action,
        where: a.status in [:pending, :executing, :failed] and not is_nil(a.message_id),
        select: a.message_id

    eligible =
      from m in Message, where: m.id not in subquery(protected) and m.id not in subquery(pending)

    strikes = from i in Infringement, where: not is_nil(i.message_id), select: i.message_id

    clean =
      from m in eligible, where: m.status in [:ok, :skipped] and m.id not in subquery(strikes)

    evidence =
      from m in eligible,
        where: m.status == :violation and m.updated_at < ^DateTime.add(now, -120, :day)

    closed =
      from a in Appeal,
        where: not is_nil(a.request) and a.decided_at < ^DateTime.add(now, -180, :day)

    [
      {"Textos sem infração · 7 dias", text_stats(clean, DateTime.add(now, -7, :day))},
      {"Mídias sem infração · 24 horas", media_stats(clean, DateTime.add(now, -1, :day))},
      {"Textos com infração · 120 dias", text_stats(evidence, now)},
      {"Mídias com infração · 120 dias", media_stats(evidence, now)},
      {"Pedidos encerrados · 180 dias",
       Repo.one(
         from a in closed,
           select: {count(), coalesce(sum(fragment("length(cast(? as blob))", a.request)), 0)}
       )}
    ]
  end

  defp text_stats(query, cutoff) do
    Repo.one(
      from m in query,
        where: not is_nil(m.text) and m.updated_at < ^cutoff,
        select: {count(), coalesce(sum(fragment("length(cast(? as blob))", m.text)), 0)}
    )
  end

  defp media_stats(query, cutoff) do
    ids = from m in query, where: m.updated_at < ^cutoff, select: m.id

    Repo.one(
      from mm in MessageMedia,
        where: mm.message_id in subquery(ids),
        select: {count(), coalesce(sum(fragment("length(?)", mm.data)), 0)}
    )
  end
end
