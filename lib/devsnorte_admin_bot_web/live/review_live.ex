defmodule DevsnorteAdminBotWeb.ReviewLive do
  use DevsnorteAdminBotWeb, :live_view

  alias DevsnorteAdminBot.Moderation

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign(socket, items: [])}

  @impl true
  def handle_params(_params, _uri, socket), do: {:noreply, load(socket)}

  @impl true
  def handle_info({:moderation, :changed}, socket), do: {:noreply, load(socket)}

  @impl true
  def handle_event("confirm", %{"id" => id}, socket) do
    result = Moderation.confirm_review(id, socket.assigns.admin_email)
    {:noreply, finish(socket, result, "Infração confirmada.")}
  end

  def handle_event("dismiss", %{"id" => id}, socket) do
    result = Moderation.dismiss_review(id, socket.assigns.admin_email)
    {:noreply, finish(socket, result, "Mensagem descartada.")}
  end

  defp finish(socket, result, success) do
    socket = load(socket)

    case result do
      {:error, reason} -> put_flash(socket, :error, error_message(reason))
      _ok -> put_flash(socket, :info, success)
    end
  end

  defp load(socket) do
    socket
    |> assign(items: Moderation.list_review())
    |> assign(review_count: Moderation.review_count())
  end

  defp review_reason("admin_status_unknown"), do: "status de admin desconhecido"
  defp review_reason(other), do: other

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
      <h1>Revisão</h1>
      <p :if={@items == []} class="muted">Nada para revisar.</p>
      <table :if={@items != []}>
        <thead>
          <tr>
            <th>Membro</th>
            <th>Mensagem</th>
            <th>Análise do Claude</th>
            <th></th>
          </tr>
        </thead>
        <tbody>
          <tr :for={item <- @items}>
            <td><.link navigate={~p"/members/#{item.member_id}"}>{item.member.name}</.link></td>
            <td>
              {item.text}
              <.message_media message={item} />
            </td>
            <td>
              <div>
                {item.verdict["category"]} · confiança {item.verdict["confidence"]}
              </div>
              <div class="muted">{item.verdict["reason_pt"]}</div>
              <div :if={item.verdict["review_reason"]} class="badge badge-warn">
                {review_reason(item.verdict["review_reason"])}
              </div>
            </td>
            <td>
              <button
                type="button"
                class="btn btn-danger"
                phx-click="confirm"
                phx-value-id={item.id}
                data-confirm="Confirmar a infração e punir o membro?"
              >
                Confirmar
              </button>
              <button type="button" class="btn" phx-click="dismiss" phx-value-id={item.id}>
                Descartar
              </button>
            </td>
          </tr>
        </tbody>
      </table>
    </Layouts.app>
    """
  end
end
