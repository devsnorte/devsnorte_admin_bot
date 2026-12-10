defmodule DevsnorteAdminBotWeb.MemberLive do
  use DevsnorteAdminBotWeb, :live_view

  alias DevsnorteAdminBot.Moderation

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, member: nil)}

  @impl true
  def handle_params(%{"id" => id}, _uri, socket) do
    {:noreply, assign(socket, member: Moderation.get_member!(id))}
  end

  @impl true
  def handle_info({:moderation, :changed}, socket) do
    {:noreply, assign(socket, member: Moderation.get_member!(socket.assigns.member.id))}
  end

  @impl true
  def handle_event("void", %{"id" => id}, socket) do
    result = Moderation.void_infringement(String.to_integer(id), socket.assigns.admin_email)
    {:noreply, finish(socket, result, "Strike anulado.")}
  end

  def handle_event("ban", _params, socket) do
    result = Moderation.ban_member(socket.assigns.member.id, socket.assigns.admin_email)
    {:noreply, finish(socket, result, "Remoção do membro enfileirada.")}
  end

  defp finish(socket, result, success) do
    socket = assign(socket, member: Moderation.get_member!(socket.assigns.member.id))

    case result do
      {:error, reason} -> put_flash(socket, :error, error_message(reason))
      _ok -> put_flash(socket, :info, success)
    end
  end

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
      <div :if={@member}>
        <h1>{@member.name}</h1>
        <p>
          <span class="muted">{@member.phone || "sem telefone"}</span>
          <.status_badge status={@member.status} />
          <button
            :if={@member.status != :removed}
            type="button"
            class="btn btn-danger"
            phx-click="ban"
            data-confirm={"Banir #{@member.name} do grupo?"}
          >
            Banir
          </button>
        </p>

        <h2>Infrações</h2>
        <p :if={@member.infringements == []} class="muted">Nenhuma infração.</p>
        <table :if={@member.infringements != []}>
          <thead>
            <tr>
              <th>Data</th>
              <th>Categoria</th>
              <th>Motivo</th>
              <th>Mensagem</th>
              <th>Criado por</th>
              <th>Status</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={i <- @member.infringements}>
              <td>{format_time(i.inserted_at)}</td>
              <td>{category_label(i.category)}</td>
              <td>{i.reason}</td>
              <td>
                {i.message && i.message.text}
                <.message_media :if={i.message} message={i.message} />
              </td>
              <td>{i.created_by}</td>
              <td>
                <span :if={i.voided_at} class="badge badge-muted">anulado por {i.voided_by}</span>
                <span :if={!i.voided_at} class="badge badge-danger">ativo</span>
                <button
                  :if={!i.voided_at}
                  type="button"
                  class="btn"
                  phx-click="void"
                  phx-value-id={i.id}
                  data-confirm="Anular este strike?"
                >
                  Anular strike
                </button>
              </td>
            </tr>
          </tbody>
        </table>

        <h2>Mensagens recentes</h2>
        <p :if={@member.messages == []} class="muted">Nenhuma mensagem.</p>
        <table :if={@member.messages != []}>
          <thead>
            <tr>
              <th>Data</th>
              <th>Texto</th>
              <th>Status</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={m <- @member.messages}>
              <td>{format_time(m.sent_at)}</td>
              <td>
                {m.text}
                <.message_media message={m} />
              </td>
              <td><.status_badge status={m.status} /></td>
            </tr>
          </tbody>
        </table>

        <h2>Ações</h2>
        <p :if={@member.actions == []} class="muted">Nenhuma ação.</p>
        <table :if={@member.actions != []}>
          <thead>
            <tr>
              <th>Data</th>
              <th>Tipo</th>
              <th>Status</th>
              <th>Erro</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={a <- @member.actions}>
              <td>{format_time(a.inserted_at)}</td>
              <td>{kind_label(a.kind)}</td>
              <td><.status_badge status={a.status} /></td>
              <td>{a.error}</td>
            </tr>
          </tbody>
        </table>
      </div>
    </Layouts.app>
    """
  end
end
