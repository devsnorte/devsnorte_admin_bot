defmodule DevsnorteAdminBotWeb.ReviewLive do
  use DevsnorteAdminBotWeb, :live_view

  alias DevsnorteAdminBot.Moderation
  alias DevsnorteAdminBot.Moderation.{Judge, Policy, ReviewFeedback}

  @impl true
  def mount(_params, _session, socket),
    do: {:ok, assign(socket, page_title: "Revisão", items: [], appeals: [])}

  @impl true
  def handle_params(_params, _uri, socket), do: {:noreply, load(socket)}

  @impl true
  def handle_info({:moderation, :changed}, socket), do: {:noreply, load(socket)}

  @impl true
  def handle_event("confirm", %{"id" => id} = params, socket) do
    result = Moderation.confirm_review(id, socket.assigns.admin_email, params["category"])
    {:noreply, finish(socket, result, "Infração confirmada.")}
  end

  def handle_event("dismiss", %{"id" => id}, socket) do
    result = Moderation.dismiss_review(id, socket.assigns.admin_email)
    {:noreply, finish(socket, result, "Mensagem descartada.")}
  end

  def handle_event("decide", %{"id" => id, "decision" => decision}, socket)
      when decision in ["void", "uphold"] do
    result = Moderation.decide_appeal(id, decision, socket.assigns.admin_email)
    message = if decision == "void", do: "Infração anulada.", else: "Infração mantida."
    {:noreply, finish(socket, result, message)}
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
    |> assign(appeals: Moderation.list_appeals(), items: Moderation.list_review())
    |> assign(review_count: Moderation.review_count())
  end

  defp review_reason("admin_status_unknown"), do: "status de admin desconhecido"

  defp review_reason("screen_mismatch"),
    do: "A triagem do texto não indicou a mesma infração que a análise da conversa."

  defp review_reason("untrusted_instruction"),
    do: "Possível instrução para o bot. Avalie a mensagem pelas regras do grupo."

  defp review_reason("oversized_input"), do: "Texto acima do limite de análise automática."
  defp review_reason("invalid_verdict"), do: "Não foi possível validar a resposta da IA."
  defp review_reason("unclear_reason"), do: "Justificativa inconclusiva"
  defp review_reason("unclear_target"), do: "Reação curta. Confira a quem ela se dirige."

  defp review_reason("bet_without_promotion"),
    do: "Confira se houve divulgação de apostas ou só uma menção."

  defp review_reason("repeated_insult_corrections"),
    do: "Três ou mais casos de insulto descartados ou anulados"

  defp review_reason("similar_correction"), do: "Caso semelhante já descartado ou anulado"
  defp review_reason(other), do: other

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      section={:review}
      admin_email={@admin_email}
      review_count={@review_count}
      enforcement={@enforcement}
      bridge={@bridge}
    >
      <.page_heading title="Revisão" count={@review_count} />
      <p :if={@items == [] and @appeals == []} class="empty"><.icon name="review" /> Nada para revisar.</p>
      <div class="review-list">
        <article :for={item <- @appeals} id={"appeal-#{item.id}"} class="review-item">
          <header class="record-head">
            <.link class="author" navigate={~p"/members/#{item.member_id}"}>
              <strong>{member_name(item.member)}</strong>
            </.link>
            <time datetime={DateTime.to_iso8601(item.appealed_at)}>{format_time(item.appealed_at)}</time>
          </header>
          <h2>Pedido de revisão</h2>
          <p :if={item.appeal_context}>
            <strong>{ReviewFeedback.context_label(item.appeal_context)}</strong> · Se você anular a infração, esse contexto poderá levar casos parecidos à revisão.
          </p>
          <p class="message-text evidence">{item.appeal}</p>
          <strong>{category_label(item.category)} · {format_time(item.inserted_at)}</strong>
          <p>{item.reason}</p>
          <.evidence :if={item.message} message={item.message} />
          <div class="actions">
            <button class="btn" phx-click="decide" phx-value-id={item.id} phx-value-decision="uphold" data-confirm="Encerrar o pedido e manter a infração?">Manter infração</button>
            <button class="btn btn-danger" phx-click="decide" phx-value-id={item.id} phx-value-decision="void" data-confirm="Anular a infração? Isso não desfaz uma remoção do grupo.">Anular infração</button>
          </div>
        </article>
        <article :for={item <- @items} id={"review-#{item.id}"} class="review-item">
          <header class="record-head">
            <.link class="author" navigate={~p"/members/#{item.member_id}"}>
              <.avatar name={member_name(item.member)} /><strong>{member_name(item.member)}</strong>
            </.link>
            <time datetime={DateTime.to_iso8601(item.sent_at)}>{format_time(item.sent_at)}</time>
          </header>
          <.evidence message={item} />
          <div class="assessment">
            <strong>{category_label(item.verdict["category"])}</strong>
            <span :if={item.verdict["confidence"]} class="muted">Confiança {confidence_label(item.verdict["confidence"])}</span>
            <p :if={item.verdict["reason_pt"]}>{item.verdict["reason_pt"]}</p>
            <p :if={item.verdict["confidence"] in 0..Policy.deletion_threshold()} class="muted">
              A exclusão automática exige confiança acima de {Policy.deletion_threshold()}%.
            </p>
            <span :if={item.verdict["standalone_violation"] == false} class="badge badge-warn">
              Depende do contexto
            </span>
            <span :if={item.verdict["review_reason"]} class="badge badge-warn">{review_reason(
              item.verdict["review_reason"]
            )}</span>
          </div>
          <p :if={item.verdict["category"] in ["sales", "group_status"]}>
            Confira a autorização prévia dos admins. Se a publicação foi autorizada, descarte a infração.
          </p>
          <div class="actions">
            <button
              type="button"
              class="btn"
              phx-click="dismiss"
              phx-value-id={item.id}
              phx-disable-with="Descartando…"
            >Descartar</button>
            <.form :if={item.verdict["category"] == "none"} for={%{}} phx-submit="confirm" phx-value-id={item.id} id={"assign-#{item.id}"}>
              <label for={"category-#{item.id}"}>Regra violada</label>
              <select id={"category-#{item.id}"} name="category" required>
                <option value="">Selecione a regra</option>
                <option :for={category <- Judge.categories()} value={category}>{category_label(category)}</option>
              </select>
              <button class="btn btn-danger" type="submit" phx-disable-with="Confirmando…" data-confirm="Confirmar a infração e aplicar a regra selecionada?">Confirmar infração</button>
            </.form>
            <button
              :if={item.verdict["category"] != "none"}
              type="button"
              class="btn btn-danger"
              phx-click="confirm"
              phx-value-id={item.id}
              phx-disable-with="Confirmando…"
              data-confirm={"Confirmar a infração de #{member_name(item.member)} e aplicar a regra?"}
            >Confirmar infração</button>
          </div>
        </article>
      </div>
    </Layouts.app>
    """
  end
end
