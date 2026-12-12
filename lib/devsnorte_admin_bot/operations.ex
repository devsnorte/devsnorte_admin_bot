defmodule DevsnorteAdminBot.Operations do
  use Oban.Worker, queue: :actions, max_attempts: 3
  import Ecto.Query
  require Logger
  alias DevsnorteAdminBot.{Appeal, Bridge, Repo}
  alias DevsnorteAdminBot.Moderation.{Action, Message}

  def stats do
    today = DateTime.utc_now(:second) |> DateTime.add(-1, :day)

    counts =
      Repo.one(
        from a in Appeal,
          where: not is_nil(a.decision),
          select:
            {count(), count(fragment("CASE WHEN ?='void' THEN 1 END", a.decision)),
             avg(fragment("unixepoch(?) - unixepoch(?)", a.decided_at, a.inserted_at))}
      )

    {closed, voided, seconds} = counts

    %{
      received: Repo.aggregate(from(m in Message, where: m.inserted_at >= ^today), :count),
      pending: Repo.aggregate(from(m in Message, where: m.status == :pending), :count),
      failed: Repo.aggregate(from(a in Action, where: a.status == :failed), :count),
      outstanding: Repo.aggregate(from(a in Appeal, where: is_nil(a.decision)), :count),
      reversed: if(closed > 0, do: "#{round(100 * voided / closed)}%", else: "—"),
      review_minutes: if(seconds, do: round(seconds / 60), else: "—"),
      db_size: size(),
      free_mb: free_mb(),
      latency:
        Repo.one(
          from m in Message,
            where: m.inserted_at >= ^today and m.status != :pending,
            select: avg(fragment("unixepoch(?) - unixepoch(?)", m.updated_at, m.inserted_at))
        ),
      usage: usage(),
      repairs:
        Repo.all(
          from e in "audit_events",
            where: e.event == "action.repair_required",
            order_by: [desc: e.id],
            limit: 10,
            select: e.target
        )
    }
  end

  defp free_mb do
    with executable when is_binary(executable) <- System.find_executable("df"),
         {output, 0} <-
           System.cmd(executable, ["-Pk", Path.dirname(Repo.config()[:database])],
             stderr_to_stdout: true
           ),
         [_, _, _, available | _] <-
           output |> String.split("\n", trim: true) |> List.last() |> String.split(),
         {kb, ""} <- Integer.parse(available) do
      div(kb, 1024)
    else
      _ -> nil
    end
  end

  defp size do
    path = Repo.config()[:database]

    Enum.reduce([path, path <> "-wal"], 0, fn f, n ->
      case File.stat(f) do
        {:ok, s} -> n + s.size
        _ -> n
      end
    end)
  end

  def track(provider, body) do
    if Application.get_env(:devsnorte_admin_bot, :metering, true), do: record(provider, body)
    :ok
  rescue
    _ ->
      Logger.warning("Não foi possível registrar o consumo de IA")
      :ok
  end

  defp record(provider, body) do
    usage = body["usage"] || %{}
    input = usage["input_tokens"] || 0
    output = usage["output_tokens"] || 0
    prices = Application.get_env(:devsnorte_admin_bot, :prices, [])

    if is_integer(input) and is_integer(output) do
      cost =
        case prices[provider] do
          {a, b} when is_number(a) and is_number(b) and input + output > 0 ->
            round(input * a + output * b)

          _ ->
            nil
        end

      Repo.insert_all("ai_usage", [
        %{
          provider: to_string(provider),
          input: input,
          output: output,
          micro_usd: cost,
          inserted_at: DateTime.utc_now(:second)
        }
      ])
    end

    :ok
  end

  defp usage do
    cutoff = DateTime.add(DateTime.utc_now(:second), -24, :hour)

    Repo.one(
      from u in "ai_usage",
        where: u.inserted_at >= ^cutoff,
        select: {count(), count(u.micro_usd), coalesce(sum(u.micro_usd), 0)}
    )
  end

  @impl true
  def perform(_) do
    now = System.system_time(:second)

    for table <- ["portal_grants", "bridge_receipts"],
        do: Repo.delete_all(from g in table, where: g.expires_at <= ^now)

    metrics = stats()

    online =
      case Bridge.health() do
        {:ok, %{"connected" => true, "logged_in" => true} = health} ->
          (health["dead"] || 0) == 0 and (health["outbox"] || 0) < 20 and
            (health["uncertain"] || 0) == 0

        _ ->
          false
      end

    if not online or metrics.failed > 0 or metrics.pending >= 20 or
         (is_integer(metrics.free_mb) and metrics.free_mb < 256) do
      Logger.warning(
        "Devs Norte: bridge=#{online} falhas=#{metrics.failed} fila=#{metrics.pending} livre_mib=#{metrics.free_mb}"
      )

      Phoenix.PubSub.broadcast(DevsnorteAdminBot.PubSub, "moderation", {:moderation, :changed})
    end

    :ok
  end
end
