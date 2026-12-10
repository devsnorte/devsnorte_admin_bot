defmodule DevsnorteAdminBotWeb.ActivityLive do
  use DevsnorteAdminBotWeb, :live_view

  alias DevsnorteAdminBot.Moderation

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, actions: [])}

  @impl true
  def handle_params(_params, _uri, socket), do: {:noreply, load(socket)}

  @impl true
  def handle_info({:moderation, :changed}, socket), do: {:noreply, load(socket)}

  @impl true
  def handle_event("retry", %{"id" => id}, socket) do
    result = Moderation.retry_action(String.to_integer(id), socket.assigns.admin_email)
    socket = load(socket)

    case result do
      :ok -> {:noreply, put_flash(socket, :info, "Ação enfileirada de novo.")}
      {:error, reason} -> {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  defp load(socket), do: assign(socket, actions: Moderation.list_actions())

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
      <h1>Atividade</h1>
      <p :if={@actions == []} class="muted">Nenhuma ação ainda.</p>
      <table :if={@actions != []}>
        <thead>
          <tr>
            <th>Data</th>
            <th>Tipo</th>
            <th>Membro</th>
            <th>Status</th>
            <th>Criado por</th>
          </tr>
        </thead>
        <tbody>
          <tr :for={a <- @actions}>
            <td>{format_time(a.inserted_at)}</td>
            <td>{kind_label(a.kind)}</td>
            <td><.link navigate={~p"/members/#{a.member_id}"}>{a.member.name}</.link></td>
            <td>
              <.status_badge status={a.status} />
              <div :if={a.status == :failed} class="banner-danger">{a.error}</div>
              <button
                :if={a.status == :failed}
                type="button"
                class="btn"
                phx-click="retry"
                phx-value-id={a.id}
              >
                Tentar novamente
              </button>
            </td>
            <td>{a.created_by}</td>
          </tr>
        </tbody>
      </table>
    </Layouts.app>
    """
  end
end
