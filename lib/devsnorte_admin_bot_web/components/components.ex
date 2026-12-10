defmodule DevsnorteAdminBotWeb.Components do
  @moduledoc "Shared moderation dashboard components and formatting."
  use DevsnorteAdminBotWeb, :html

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

  def category_label(:sound_sticker), do: "figurinha com som"
  def category_label(:voice_note), do: "mensagem de voz"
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
