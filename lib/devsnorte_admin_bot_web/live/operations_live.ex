defmodule DevsnorteAdminBotWeb.OperationsLive do
  use DevsnorteAdminBotWeb, :live_view
  alias DevsnorteAdminBot.{Operations, Privacy.Retention}
  @impl true
  def mount(_, _, socket) do
    if connected?(socket), do: :timer.send_interval(60_000, :refresh)

    {:ok,
     assign(socket,
       page_title: "Operação",
       stats: Operations.stats(),
       preview: Retention.preview()
     )}
  end

  @impl true
  def handle_info(:refresh, socket),
    do:
      {:noreply,
       assign(socket, stats: Operations.stats(), preview: Retention.preview())
       |> assign_async(:bridge, fn -> {:ok, %{bridge: DevsnorteAdminBot.Bridge.health()}} end)}

  def handle_info({:moderation, :changed}, socket), do: {:noreply, socket}

  defp delivery({:ok, health}) do
    "WhatsApp · #{health["outbox"] || 0} envios pendentes · #{health["dead"] || 0} em quarentena · #{health["uncertain"] || 0} ações sem confirmação"
  end

  defp cost({0, _, _}), do: "Sem chamadas registradas"
  defp cost({all, 0, _}), do: "#{all} chamadas sem tarifa configurada ou consumo informado"

  defp cost({all, priced, total}),
    do: "US$ #{Float.round(total / 1_000_000, 4)} estimados em #{priced} de #{all} chamadas"

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} section={:operations} admin_email={@admin_email} review_count={@review_count} enforcement={@enforcement} bridge={@bridge}>
      <h1>Operação</h1>
      <p :if={@bridge.ok? && match?({:ok,_},@bridge.result)} class="muted">{delivery(@bridge.result)}</p>
      <section class="history">
        <h2>Moderação</h2>
        <p>{@stats.received} mensagens nas últimas 24 horas · {@stats.pending} pendentes · {@stats.failed} ações com falha</p>
        <p>{@stats.outstanding} pedidos abertos · {@stats.reversed} de reversões · Tempo médio de revisão em minutos {@stats.review_minutes}</p>
        <p>Banco e WAL · {Float.round(@stats.db_size/1_048_576,2)} MiB · Espaço livre {@stats.free_mb || "—"} MiB</p>
        <p>Tempo médio até a última atualização das mensagens processadas em 24 h · {if @stats.latency, do: round(@stats.latency), else: "—"} s</p>
        <p>IA nas últimas 24 horas · {cost(@stats.usage)}</p>
        <p :if={@stats.repairs != [] && @role==:admin} class="banner-warn">Confira as ações após anulação · {Enum.join(@stats.repairs,", ")}</p>
      </section>
      <section class="history">
        <h2>Simulação de retenção</h2>
        <p>Casos abertos estão protegidos. Nenhum conteúdo será apagado.</p>
        <ul class="feed">
          <li :for={{label,{count,bytes}} <- @preview} class="entry"><strong>{label}</strong><p>{count} registros · {bytes} bytes</p></li>
        </ul>
      </section>
    </Layouts.app>
    """
  end
end
