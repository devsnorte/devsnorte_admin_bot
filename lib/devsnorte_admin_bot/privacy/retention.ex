defmodule DevsnorteAdminBot.Privacy.Retention do
  @moduledoc """
  Removes expired content from the active moderation database. The preview and
  worker use the same queries. Message IDs, timestamps, scores and appeal outcomes
  stay intact for deduplication, rankings, strike counts and review history.
  """
  use Oban.Worker, queue: :actions, max_attempts: 3

  import Ecto.Query
  alias DevsnorteAdminBot.{Appeal, Audit, Repo}
  alias DevsnorteAdminBot.Moderation.{Action, Infringement, Message, MessageMedia}

  @periods %{media_hours: 24, text_days: 7, evidence_days: 120, appeal_days: 180}

  def periods, do: @periods
  def enabled?, do: Application.get_env(:devsnorte_admin_bot, :retention_enabled, false)

  def preview(now \\ DateTime.utc_now(:second)) do
    for {kind, label, query} <- rules(now), do: {label, stats(kind, query)}
  end

  def last_run do
    Repo.one(
      from e in "audit_events",
        where: e.event == "retention.completed",
        order_by: [desc: e.id],
        limit: 1,
        select: %{at: type(e.inserted_at, :utc_datetime), count: e.target}
    )
  end

  @impl Oban.Worker
  def perform(_job) do
    if enabled?() do
      total =
        for {kind, _, query} <- rules(DateTime.utc_now(:second)), reduce: 0 do
          count -> count + purge(kind, query, 0)
        end

      Audit.record("system", "retention.completed", total)

      if total > 0 do
        Phoenix.PubSub.broadcast(DevsnorteAdminBot.PubSub, "moderation", {:moderation, :changed})
      end
    end

    :ok
  end

  defp rules(now) do
    pending =
      from a in Action,
        where: a.status in [:pending, :executing, :failed] and not is_nil(a.message_id),
        select: a.message_id

    eligible =
      from m in Message,
        left_join: i in Infringement,
        on: i.message_id == m.id,
        left_join: a in Appeal,
        on: a.infringement_id == i.id,
        where: is_nil(a.id) or not is_nil(a.decision),
        where: m.id not in subquery(pending)

    clean = from [m, i] in eligible, where: m.status in [:ok, :skipped] and is_nil(i.id)
    evidence = from m in eligible, where: m.status == :violation
    evidence_cutoff = DateTime.add(now, -@periods.evidence_days, :day)

    closed =
      from a in Appeal,
        join: i in Infringement,
        on: i.id == a.infringement_id,
        where:
          not is_nil(a.decision) and
            a.decided_at <= ^DateTime.add(now, -@periods.appeal_days, :day),
        where: is_nil(i.message_id) or i.message_id not in subquery(pending),
        where:
          not is_nil(a.request) or not is_nil(a.context) or not is_nil(a.response) or
            not is_nil(i.appeal)

    [
      {:text, "Textos e avaliações sem infração · #{@periods.text_days} dias",
       texts(clean, DateTime.add(now, -@periods.text_days, :day))},
      {:media, "Mídias sem infração · #{@periods.media_hours} horas",
       media(clean, DateTime.add(now, -@periods.media_hours, :hour))},
      {:text, "Textos e avaliações com infração · #{@periods.evidence_days} dias",
       texts(evidence, evidence_cutoff)},
      {:media, "Mídias com infração · #{@periods.evidence_days} dias",
       media(evidence, evidence_cutoff)},
      {:appeal, "Pedidos encerrados · #{@periods.appeal_days} dias", closed}
    ]
  end

  defp texts(query, cutoff) do
    from [m, i] in query,
      where: m.updated_at <= ^cutoff,
      where:
        not is_nil(m.text) or not is_nil(m.screen) or not is_nil(m.verdict) or
          not is_nil(i.reason)
  end

  defp media(query, cutoff) do
    ids = from m in query, where: m.updated_at <= ^cutoff, select: m.id
    from mm in MessageMedia, where: mm.message_id in subquery(ids)
  end

  defmacrop bytes(field) do
    quote do: fragment("length(cast(coalesce(?, '') as blob))", unquote(field))
  end

  defp stats(:text, query) do
    Repo.one(
      from [m, i] in query,
        select:
          {count(),
           coalesce(sum(bytes(m.text) + bytes(m.screen) + bytes(m.verdict) + bytes(i.reason)), 0)}
    )
  end

  defp stats(:media, query) do
    Repo.one(
      from mm in query, select: {count(), coalesce(sum(fragment("length(?)", mm.data)), 0)}
    )
  end

  defp stats(:appeal, query) do
    Repo.one(
      from [a, i] in query,
        select:
          {count(),
           coalesce(
             sum(bytes(a.request) + bytes(a.context) + bytes(a.response) + bytes(i.appeal)),
             0
           )}
    )
  end

  # Acquire the SQLite write lock before selecting each batch. A review or edit
  # committed between batches is therefore visible before removing more content.
  defp purge(kind, query, count) do
    size = if kind == :media, do: 10, else: 200

    {:ok, n} =
      Repo.transaction(
        fn ->
          ids = Repo.all(from row in query, limit: ^size, select: row.id)
          if ids != [], do: clear(kind, ids)
          length(ids)
        end,
        mode: :immediate
      )

    if n == size, do: purge(kind, query, count + n), else: count + n
  end

  defp clear(:media, ids) do
    Repo.delete_all(from mm in MessageMedia, where: mm.id in ^ids)
  end

  defp clear(:text, ids) do
    # SQLite encodes a bound nil for a :map as the JSON string "null".
    # Store SQL NULL so the next batch cannot select the same rows again.
    Repo.update_all(
      from(m in Message,
        where: m.id in ^ids,
        update: [set: [text: nil, screen: fragment("NULL"), verdict: fragment("NULL")]]
      ),
      []
    )

    Repo.update_all(from(i in Infringement, where: i.message_id in ^ids), set: [reason: nil])
  end

  defp clear(:appeal, ids) do
    appeals = from a in Appeal, where: a.id in ^ids
    strikes = from a in appeals, select: a.infringement_id
    Repo.update_all(from(i in Infringement, where: i.id in subquery(strikes)), set: [appeal: nil])
    Repo.update_all(appeals, set: [request: nil, context: nil, response: nil])
  end
end
