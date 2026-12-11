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
    next = now |> Rankings.week_start() |> Date.add(7) |> Rankings.week_boundary()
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
      <div class="page-heading"><h1>Ranking semanal</h1></div>
      <form :if={length(@groups) > 1} id="ranking-group" phx-change="select_group">
        <label for="group">Grupo</label>
        <select id="group" name="group">
          <option :for={group <- @groups} value={group} selected={group == @group}>
            {group_name(group)}
          </option>
        </select>
      </form>
      <div class="ranking-period">
        <strong :if={@group && length(@groups) == 1}>{group_name(@group)}</strong>
        <span>
          {Calendar.strftime(@start, "%d/%m")} a {Calendar.strftime(@finish, "%d/%m/%Y")} · Horário de Belém
        </span>
      </div>
      <p class="ranking-rule">
        Cada mensagem aprovada vale 1 ponto, sem limite diário. Mensagens de administradores
        também contam. Mensagens de voz e figurinhas com som ficam fora do ranking.
      </p>
      <p :if={@rows == []} class="empty"><.icon name="ranking" /> Ninguém pontuou neste grupo nesta semana.</p>
      <div :if={@rows != []} class="ranking-board">
        <table>
          <caption class="sr-only">Os dez participantes com mais pontos nesta semana</caption>
          <thead>
            <tr>
              <th scope="col">Posição</th><th scope="col">Participante</th><th scope="col">Pontos</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={row <- @rows} id={"rank-member-#{row.member_id}"}>
              <td>{row.place}º</td>
              <th scope="row">
                <.link class="member-link" navigate={~p"/members/#{row.member_id}"}>
                  {Rankings.name(row)}
                </.link>
              </th>
              <td>{row.score}</td>
            </tr>
          </tbody>
        </table>
      </div>
    </Layouts.app>
    """
  end
end
