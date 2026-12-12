defmodule DevsnorteAdminBotWeb.PortalHTML do
  use DevsnorteAdminBotWeb, :html
  import DevsnorteAdminBotWeb.Components
  alias DevsnorteAdminBot.Moderation.Policy

  def index(assigns) do
    ~H"""
    <header class="masthead">
      <div class="masthead-inner portal">
        <div class="brand">
          <span class="north-mark" aria-hidden="true"></span>
          <div><strong>Devs Norte</strong><span>Área do membro</span></div>
        </div>
        <.form :if={@items} for={%{}} action={~p"/infracoes/sair"}>
          <button class="btn">Sair</button>
          <button class="btn" name="all" value="true">Sair de todos</button>
        </.form>
      </div>
    </header>
    <main class="container portal">
      <h1>Minhas infrações</h1>
      <p :if={msg = Phoenix.Flash.get(@flash, :info)} class="banner-ok" role="status">{msg}</p>
      <p :if={msg = Phoenix.Flash.get(@flash, :error)} class="banner-danger" role="alert">{msg}</p>
      <%= if @items do %>
        <p class="muted">As infrações contam por {Policy.strike_window_days()} dias. Você pode pedir uma revisão por infração.</p>
        <p :if={@items == []} class="empty">Nenhuma infração registrada para este WhatsApp.</p>
        <article :for={item <- @items} class="review-item">
          <header class="record-head">
            <h2>{category_label(item.category)}</h2>
            <span class="badge">{status(item)}</span>
          </header>
          <time datetime={DateTime.to_iso8601(item.inserted_at)}>{format_time(item.inserted_at)} UTC</time>
          <p>{item.public_reason}</p>
          <p :if={item.appeal} class="evidence"><strong>Seu pedido</strong><br />{item.appeal}</p>
          <p :if={item.response && !item.voided_at}>{item.response}</p>
          <details :if={!item.requested && !item.voided_at}>
            <summary>Solicitar revisão</summary>
            <.form for={%{}} action={~p"/infracoes/#{item.id}/revisao"}>
              <label for={"appeal-#{item.id}"}>O que os admins devem levar em conta?</label>
              <textarea id={"appeal-#{item.id}"} name="appeal" rows="4" maxlength="1000" required></textarea>
              <button class="btn">Enviar pedido</button>
            </.form>
          </details>
        </article>
        <.link :if={@cursor} href={~p"/infracoes?#{[antes: @cursor]}"}>Infrações anteriores</.link>
      <% else %>
        <p>Confirme seu WhatsApp para consultar o histórico e pedir uma revisão aos admins.</p>
        <section class="review-item">
          <h2>Peça seu código</h2>
          <p>Envie <strong>/infracoes</strong> em uma conversa privada com o bot do Devs Norte. O código vale por 5 minutos.</p>
          <a :if={@whatsapp} href={@whatsapp} target="_blank" rel="noopener noreferrer">Abrir conversa no WhatsApp</a>
          <.form for={%{}} action={~p"/infracoes/entrar"}>
            <label for="code">Código de uso único</label>
            <input id="code" name="portal_code" autocomplete="one-time-code" autocapitalize="characters" spellcheck="false" required maxlength="64" />
            <button class="btn">Consultar infrações</button>
          </.form>
        </section>
      <% end %>
    </main>
    """
  end

  defp status(%{voided_at: at}) when not is_nil(at), do: "Anulada"
  defp status(%{upheld_at: at}) when not is_nil(at), do: "Infração mantida"
  defp status(%{appeal: appeal}) when not is_nil(appeal), do: "Em revisão"

  defp status(item) do
    cutoff = DateTime.add(DateTime.utc_now(:second), -Policy.strike_window_days(), :day)
    if DateTime.before?(item.inserted_at, cutoff), do: "Expirada", else: "Ativa"
  end
end
