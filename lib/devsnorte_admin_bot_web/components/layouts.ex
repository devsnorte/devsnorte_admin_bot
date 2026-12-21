defmodule DevsnorteAdminBotWeb.Layouts do
  @moduledoc """
  Layouts for the admin dashboard. `root.html.heex` is the HTML skeleton.
  """
  use DevsnorteAdminBotWeb, :html

  import DevsnorteAdminBotWeb.Components, only: [icon: 1]

  attr :section, :atom,
    required: true,
    values: [:members, :review, :activity, :ranking, :operations]

  attr :flash, :map, required: true
  attr :admin_email, :string, required: true
  attr :review_count, :integer, required: true
  attr :enforcement, :atom, required: true
  attr :bridge, Phoenix.LiveView.AsyncResult, required: true
  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <a class="skip-link" href="#conteudo">Pular para o conteúdo</a>
    <header class="masthead">
      <div class="masthead-inner">
        <div class="brand">
          <span class="north-mark" aria-hidden="true"></span>
          <div><strong>Devs Norte</strong><span>Moderação</span></div>
        </div>
        <nav :if={DevsnorteAdminBot.Roles.role(@admin_email) != :reader} class="primary-nav" aria-label="Navegação principal">
          <.link navigate={~p"/"} aria-current={if @section == :members, do: "page"}>
            <.icon name="members" /> Membros
          </.link>
          <.link navigate={~p"/review"} aria-current={if @section == :review, do: "page"}>
            <.icon name="review" /> Revisão
            <span :if={@review_count > 0} class="nav-count">{@review_count}</span>
          </.link>
          <.link navigate={~p"/activity"} aria-current={if @section == :activity, do: "page"}>
            <.icon name="activity" /> Atividade
          </.link>
          <.link navigate={~p"/ranking"} aria-current={if @section == :ranking, do: "page"}>
            <.icon name="ranking" /> Ranking
          </.link>
        </nav>
        <details class="account">
          <summary aria-label="Conta de administrador"><.icon name="account" /></summary>
          <div><strong>Conta de administrador</strong><span>{@admin_email}</span><.link navigate={~p"/operations"}>Operação</.link></div>
        </details>
      </div>
    </header>

    <main id="conteudo" tabindex="-1" class="container">
      <p :if={!@enforcement} class="banner-warn">
        <strong>Modo de simulação</strong> O bot só registra o que faria.
      </p>
      <p :if={@enforcement == :sound_stickers} class="banner-warn">
        O bot apaga apenas figurinhas com som. As demais ações ficam em simulação.
      </p>
      <p :if={@enforcement == :group_media && @section != :ranking} class="banner-warn">
        <strong>Regra do Devs Norte</strong>
        Mensagens de voz e figurinhas com som de membros geram uma infração e são apagadas.
      </p>
      <p :if={@enforcement == :group_rules && @section != :ranking} class="banner-warn">
        <strong>Moderação ativa no Devs Norte</strong>
        <%= if DevsnorteAdminBot.Moderation.Policy.auto_ban?() do %>
          Três infrações em 90 dias, divulgação de apostas ou reincidência em spam de figurinhas geram remoção.
        <% else %>
          Remoções automáticas pausadas. Os administradores ainda podem remover membros pelo painel.
        <% end %>
      </p>
      <.bridge_banner bridge={@bridge} />
      <p :if={msg = Phoenix.Flash.get(@flash, :info)} class="banner-ok" role="status">{msg}</p>
      <p :if={msg = Phoenix.Flash.get(@flash, :error)} class="banner-danger" role="alert">{msg}</p>

      {render_slot(@inner_block)}
    </main>
    """
  end

  attr :bridge, Phoenix.LiveView.AsyncResult, required: true

  defp bridge_banner(
         %{bridge: %{ok?: true, result: {:ok, %{"logged_in" => true, "connected" => true}}}} =
           assigns
       ),
       do: ~H""

  defp bridge_banner(%{bridge: %{ok?: true, result: {:ok, _health}}} = assigns) do
    ~H"""
    <p class="banner-danger">WhatsApp desconectado — escaneie o QR de novo (wa-bridge link)</p>
    """
  end

  defp bridge_banner(%{bridge: %{loading: loading}} = assigns) when loading != nil, do: ~H""

  defp bridge_banner(assigns) do
    ~H"""
    <p class="banner-danger">Bridge inacessível</p>
    """
  end

  embed_templates "layouts/*"
end
