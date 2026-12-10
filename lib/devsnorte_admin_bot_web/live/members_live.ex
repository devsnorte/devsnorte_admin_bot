defmodule DevsnorteAdminBotWeb.MembersLive do
  use DevsnorteAdminBotWeb, :live_view

  alias DevsnorteAdminBot.Moderation

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, members: [])}

  @impl true
  def handle_params(_params, _uri, socket), do: {:noreply, load(socket)}

  @impl true
  def handle_info({:moderation, :changed}, socket), do: {:noreply, load(socket)}

  defp load(socket), do: assign(socket, members: Moderation.list_members())

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      admin_email={@admin_email}
      review_count={@review_count}
      enforcement={@enforcement}
      bridge={@bridge}
    >
      <h1>Membros</h1>
      <p :if={@members == []} class="muted">Nenhum membro ainda.</p>
      <table :if={@members != []}>
        <thead>
          <tr>
            <th>Nome</th>
            <th>Telefone</th>
            <th>Strikes ativos</th>
            <th>Total</th>
            <th>Status</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={member <- @members}>
            <td><.link navigate={~p"/members/#{member.id}"}>{member.name}</.link></td>
            <td>{member.phone || "—"}</td>
            <td>{member.active_strikes}</td>
            <td>{member.total_strikes}</td>
            <td><.status_badge status={member.status} /></td>
          </tr>
        </tbody>
      </table>
    </Layouts.app>
    """
  end
end
