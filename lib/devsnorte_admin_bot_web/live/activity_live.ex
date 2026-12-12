defmodule DevsnorteAdminBotWeb.ActivityLive do
  use DevsnorteAdminBotWeb, :live_view

  alias DevsnorteAdminBot.Moderation

  @impl true
  def mount(_params, _session, socket),
    do: {:ok, assign(socket, page_title: "Atividade", actions: [])}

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
      section={:activity}
      admin_email={@admin_email}
      review_count={@review_count}
      enforcement={@enforcement}
      bridge={@bridge}
    >
      <.link navigate={~p"/operations"}>Saúde e retenção</.link>
      <.page_heading title="Atividade" count={length(@actions)} />
      <p :if={@actions == []} class="empty"><.icon name="activity" /> Nenhuma ação ainda.</p>
      <ol :if={@actions != []} class="feed" aria-label="Atividade recente">
        <li :for={a <- @actions} id={"action-#{a.id}"} class="entry">
          <div class="entry-title">
            <strong>{kind_label(a.kind)}</strong><.status_badge status={a.status} />
          </div>
          <.link class="member-link" navigate={~p"/members/#{a.member_id}"}>{member_name(a.member)}</.link>
          <div class="meta">
            <time datetime={DateTime.to_iso8601(a.inserted_at)}>{format_time(a.inserted_at)}</time><span>Por {a.created_by}</span>
          </div>
          <p :if={a.error} class="error-detail">{a.error}</p>
          <button
            :if={@role==:admin and a.status == :failed}
            type="button"
            class="btn"
            phx-click="retry"
            phx-value-id={a.id}
            phx-disable-with="Enfileirando…"
          >Tentar novamente</button>
        </li>
      </ol>
    </Layouts.app>
    """
  end
end
