defmodule DevsnorteAdminBotWeb.MemberLive do
  use DevsnorteAdminBotWeb, :live_view

  alias DevsnorteAdminBot.Moderation

  @impl true
  def mount(_params, _session, socket),
    do: {:ok, assign(socket, page_title: "Membro", member: nil)}

  @impl true
  def handle_params(%{"id" => id}, _uri, socket) do
    member = Moderation.get_member!(id)
    {:noreply, assign(socket, member: member, page_title: member_name(member))}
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
      section={:members}
      admin_email={@admin_email}
      review_count={@review_count}
      enforcement={@enforcement}
      bridge={@bridge}
    >
      <div :if={@member}>
        <.link navigate={~p"/"} class="back-link"><.icon name="back" /> Membros</.link>
        <header class="profile">
          <.avatar name={member_name(@member)} />
          <div>
            <h1>{member_name(@member)}</h1><div class="profile-meta">
              <span>{@member.phone || "Sem telefone"}</span><.status_badge status={@member.status} />
            </div>
          </div>
          <details :if={@role==:admin and @member.status != :removed} id="manage-member" class="manage">
            <summary class="btn"><.icon name="settings" /> Gerenciar</summary>
            <button
              type="button"
              class="btn btn-danger"
              phx-click="ban"
              phx-disable-with="Enfileirando…"
              data-confirm={"Banir #{member_name(@member)} do grupo?"}
            >Banir do grupo</button>
          </details>
        </header>
        <nav class="section-nav" aria-label="Histórico do membro">
          <a href="#infracoes">Infrações</a>
          <a href="#mensagens">Mensagens</a>
          <a href="#acoes">Ações</a>
        </nav>

        <section id="infracoes" class="history">
          <h2>Infrações <span class="count">{length(@member.infringements)}</span></h2>
          <p :if={@member.infringements == []} class="empty">Nenhuma infração.</p>
          <ul :if={@member.infringements != []} class="feed">
            <li :for={i <- @member.infringements} id={"infringement-#{i.id}"} class="entry">
              <div class="entry-title">
                <strong>{category_label(i.category)}</strong>
                <span :if={i.voided_at} class="badge badge-muted">anulado por {i.voided_by}</span>
                <span :if={!i.voided_at} class="badge badge-danger">ativo</span>
              </div>
              <p>{i.reason}</p>
              <.evidence :if={i.message} message={i.message} />
              <div class="meta">
                <time datetime={DateTime.to_iso8601(i.inserted_at)}>{format_time(i.inserted_at)}</time><span>Por {i.created_by}</span>
              </div>
              <button
                :if={!i.voided_at}
                type="button"
                class="btn"
                phx-click="void"
                phx-value-id={i.id}
                phx-disable-with="Anulando…"
                data-confirm="Anular este strike?"
              >Anular strike</button>
            </li>
          </ul>
        </section>
        <section id="mensagens" class="history">
          <h2>Mensagens recentes <span class="count">{length(@member.messages)}</span></h2>
          <p :if={@member.messages == []} class="empty">Nenhuma mensagem.</p>
          <ul :if={@member.messages != []} class="feed">
            <li :for={m <- @member.messages} id={"message-#{m.id}"} class="entry">
              <div class="entry-title">
                <time datetime={DateTime.to_iso8601(m.sent_at)}>{format_time(m.sent_at)}</time><.status_badge status={
                  m.status
                } />
              </div>
              <.evidence message={m} />
            </li>
          </ul>
        </section>
        <section id="acoes" class="history">
          <h2>Ações <span class="count">{length(@member.actions)}</span></h2>
          <p :if={@member.actions == []} class="empty">Nenhuma ação.</p>
          <ul :if={@member.actions != []} class="feed">
            <li :for={a <- @member.actions} id={"action-#{a.id}"} class="entry">
              <div class="entry-title">
                <strong>{kind_label(a.kind)}</strong><.status_badge status={a.status} />
              </div>
              <time datetime={DateTime.to_iso8601(a.inserted_at)}>{format_time(a.inserted_at)}</time>
              <p :if={a.error} class="error-detail">{a.error}</p>
            </li>
          </ul>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
