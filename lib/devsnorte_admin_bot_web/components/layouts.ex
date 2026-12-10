defmodule DevsnorteAdminBotWeb.Layouts do
  @moduledoc """
  Layouts for the admin dashboard. `root.html.heex` is the HTML skeleton.
  """
  use DevsnorteAdminBotWeb, :html

  attr :flash, :map, required: true
  attr :admin_email, :string, required: true
  attr :review_count, :integer, required: true
  attr :enforcement, :atom, required: true
  attr :bridge, Phoenix.LiveView.AsyncResult, required: true
  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <main class="container">
      <header class="topbar">
        <nav>
          <.link navigate={~p"/"}>Membros</.link>
          <.link navigate={~p"/review"}>
            Revisão <span :if={@review_count > 0} class="badge badge-warn">{@review_count}</span>
          </.link>
          <.link navigate={~p"/activity"}>Atividade</.link>
        </nav>
        <span class="muted">{@admin_email}</span>
      </header>

      <p :if={!@enforcement} class="banner-warn">
        ENFORCEMENT DESLIGADO — o bot só registra o que faria
      </p>
      <p :if={@enforcement == :sound_stickers} class="banner-warn">
        O bot apaga apenas figurinhas com som. As demais ações ficam em simulação.
      </p>
      <p :if={@enforcement == :group_media} class="banner-warn">
        No Devs Norte, o bot apaga mensagens de voz e figurinhas com som e registra uma infração por mensagem.
      </p>
      <.bridge_banner bridge={@bridge} />
      <p :if={msg = Phoenix.Flash.get(@flash, :info)} class="banner-ok" role="status">{msg}</p>
      <p :if={msg = Phoenix.Flash.get(@flash, :error)} class="banner-danger" role="alert">{msg}</p>

      {render_slot(@inner_block)}
    </main>
    """
  end

  attr :bridge, Phoenix.LiveView.AsyncResult, required: true

  defp bridge_banner(%{bridge: %{ok?: true, result: {:ok, %{"logged_in" => true}}}} = assigns),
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
