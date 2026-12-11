defmodule DevsnorteAdminBotWeb.RankingLive do
  use DevsnorteAdminBotWeb, :live_view

  alias DevsnorteAdminBot.Moderation.Policy
  alias DevsnorteAdminBot.Rankings

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: schedule_rollover()
    {:ok, assign(socket, page_title: "Ranking semanal")}
  end

  @impl true
  def handle_params(params, _uri, socket), do: {:noreply, load(socket, params["group"])}

  @impl true
  def handle_info({:moderation, :changed}, socket),
    do: {:noreply, load(socket, socket.assigns.group)}

  def handle_info(:new_week, socket) do
    schedule_rollover()
    {:noreply, load(socket, socket.assigns.group)}
  end

  @impl true
  def handle_event("select_group", %{"group" => group}, socket),
    do: {:noreply, push_patch(socket, to: ~p"/ranking?#{[group: group]}")}

  defp schedule_rollover do
    now = DateTime.utc_now()
    next = now |> Rankings.week_start() |> Date.add(7) |> Rankings.day_start()
    Process.send_after(self(), :new_week, DateTime.diff(next, now, :millisecond) + 1)
  end

  defp load(socket, requested) do
    groups = Rankings.groups()
    group = if requested in groups, do: requested, else: List.first(groups)
    now = DateTime.utc_now(:second)
    start = Rankings.week_start(now)

    assign(socket,
      groups: groups,
      group: group,
      start: start,
      finish: Date.add(start, 6),
      rows: if(group, do: Rankings.top(group, now), else: [])
    )
  end

  defp group_name(group) do
    if Policy.live_group?(group),
      do: "Devs Norte",
      else: "Grupo #{String.replace_suffix(group, "@g.us", "")}"
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      section={:ranking}
      admin_email={@admin_email}
      review_count={@review_count}
      enforcement={@enforcement}
      bridge={@bridge}
    >
      <section class="ranking" aria-labelledby="ranking-title">
        <header class="ranking-head">
          <strong :if={@group && length(@groups) == 1} class="ranking-group-name">
            {group_name(@group)}
          </strong>
          <form :if={length(@groups) > 1} id="ranking-group" phx-change="select_group">
            <label for="group">Grupo</label>
            <select id="group" name="group">
              <option :for={group <- @groups} value={group} selected={group == @group}>
                {group_name(group)}
              </option>
            </select>
          </form>
          <h1 id="ranking-title">Ranking semanal</h1>
          <p class="ranking-period">
            <time datetime={Date.to_iso8601(@start)}>{Calendar.strftime(@start, "%d/%m")}</time>
            a <time datetime={Date.to_iso8601(@finish)}>{Calendar.strftime(@finish, "%d/%m/%Y")}</time>
          </p>
        </header>

        <p :if={@rows == []} class="empty">
          <.icon name="ranking" /> Ninguém pontuou neste grupo nesta semana.
        </p>
        <ol :if={@rows != []} class="standings" role="list" aria-label="Até dez participantes com mais pontos">
          <li
            :for={row <- @rows}
            id={"rank-member-#{row.member_id}"}
            class={row.place == 1 && "standings-leader"}
          >
            <.link navigate={~p"/members/#{row.member_id}"} class="standings-link">
              <span class="standings-place">{row.place}º<span class="sr-only"> lugar</span></span>
              <bdi class="standings-name">{Rankings.name(row)}</bdi>
              <span class="standings-score">
                <strong>{row.score}</strong>
                <span>{if abs(row.score) == 1, do: "ponto", else: "pontos"}</span>
              </span>
            </.link>
          </li>
        </ol>

        <details id="ranking-rules" class="ranking-rules">
          <summary>Como os pontos são contados</summary>
          <p :if={Policy.live_group?(@group)}>
            No Devs Norte, conversas sobre tecnologia valem 3 pontos. Vagas, encontros e outras
            mensagens da comunidade valem 1 ponto. Um assunto claramente fora de tecnologia e
            da comunidade desconta 1 ponto. Respostas curtas usam as últimas seis mensagens
            dos 15 minutos anteriores. Mensagens de assunto incerto ou sem texto valem 0 pontos.
          </p>
          <p :if={!Policy.live_group?(@group)}>Cada mensagem aprovada vale 1 ponto.</p>
          <p>
            A contagem é semanal, sem limite diário. Mensagens de administradores também contam.
            Mensagens de voz e figurinhas com som ficam fora do ranking.
            A semana começa na segunda-feira, à meia-noite, no horário de Belém.
          </p>
        </details>
      </section>
    </Layouts.app>
    """
  end
end
