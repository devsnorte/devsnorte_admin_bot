defmodule DevsnorteAdminBotWeb.Components do
  @moduledoc """
  Shared dashboard pieces: the page shell (`app/1`: nav, banners, flash), status badges and
  date formatting. Imported into every LiveView.
  """
  use DevsnorteAdminBotWeb, :html

  attr :flash, :map, required: true
  attr :admin_email, :string, required: true
  attr :review_count, :integer, required: true
  attr :enforcement, :boolean, required: true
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

  attr :message, :map, required: true, doc: "a `Message` with `:media` preloaded"

  @doc "Thumbnails of a message's images (all frames of an animated sticker/GIF)."
  def message_media(assigns) do
    ~H"""
    <div :if={@message.media != []} class="media">
      <img
        :for={mm <- @message.media}
        src={~p"/media/#{@message.id}/#{mm.position}"}
        alt="Imagem enviada na mensagem"
        loading="lazy"
        style="max-width: 240px"
      />
    </div>
    """
  end

  attr :status, :atom, required: true

  def status_badge(assigns) do
    ~H"""
    <span class={["badge", badge_class(@status)]}>{status_label(@status)}</span>
    """
  end

  defp badge_class(status) when status in [:active, :done], do: "badge-ok"
  defp badge_class(status) when status in [:pending, :review, :flagged], do: "badge-warn"

  defp badge_class(status) when status in [:removed, :failed, :violation, :error],
    do: "badge-danger"

  defp badge_class(_status), do: "badge-muted"

  defp status_label(:active), do: "ativo"
  defp status_label(:removed), do: "removido"
  defp status_label(:pending), do: "pendente"
  defp status_label(:done), do: "feito"
  defp status_label(:skipped), do: "ignorado"
  defp status_label(:failed), do: "falhou"
  defp status_label(:ok), do: "ok"
  defp status_label(:review), do: "revisão"
  defp status_label(:flagged), do: "sinalizada"
  defp status_label(:violation), do: "violação"
  defp status_label(:error), do: "erro"

  def kind_label(:delete_message), do: "apagar mensagem"
  def kind_label(:remove_member), do: "remover membro"

  def category_label(category), do: to_string(category)

  def format_time(nil), do: "—"
  def format_time(%DateTime{} = at), do: Calendar.strftime(at, "%d/%m/%Y %H:%M")

  @doc "Portuguese flash text for a context-function error reason."
  def error_message(:already_voided), do: "Este strike já foi anulado."
  def error_message(:not_found), do: "Registro não encontrado."
  def error_message(:already_removed), do: "O membro já foi removido."
  def error_message(:ban_pending), do: "Já existe uma remoção pendente para este membro."
  def error_message(:no_messages), do: "Sem mensagens do membro: não há grupo para a remoção."
  def error_message(:not_in_review), do: "Esta mensagem não está mais em revisão."
  def error_message(:no_category), do: "Sem categoria: não dá para confirmar, descarte."
  def error_message(:not_failed), do: "Esta ação não está com falha."
  def error_message(reason), do: "Erro inesperado: #{inspect(reason)}"
end
