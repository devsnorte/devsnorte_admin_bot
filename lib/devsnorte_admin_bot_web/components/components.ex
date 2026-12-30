defmodule DevsnorteAdminBotWeb.Components do
  @moduledoc "Shared moderation dashboard components and formatting."
  use DevsnorteAdminBotWeb, :html

  alias DevsnorteAdminBot.Moderation.Policy
  alias DevsnorteAdminBot.Rankings

  @icons %{
    "members" =>
      "M16 20v-2a4 4 0 0 0-4-4H8a4 4 0 0 0-4 4v2 M14 8a4 4 0 1 1-8 0 4 4 0 0 1 8 0 M17 5a3.5 3.5 0 0 1 0 7 M19 15a4 4 0 0 1 2 3.5V20",
    "review" =>
      "M9 5H6a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7a2 2 0 0 0-2-2h-3 M9 3h6v4H9z M8 14l3 3 5-6",
    "activity" => "M2 12h5l3-8 4 16 3-8h5",
    "ranking" => "M3 20h18 M4 20V10h5v10 M9 20V4h6v16 M15 20v-7h5v7",
    "search" => "M17 10a7 7 0 1 1-14 0 7 7 0 0 1 14 0 M15 15l6 6",
    "next" => "m9 5 7 7-7 7",
    "back" => "m11 5-7 7 7 7 M4 12h16",
    "account" => "M16 8a4 4 0 1 1-8 0 4 4 0 0 1 8 0 M4 21a8 8 0 0 1 16 0",
    "settings" =>
      "M4 7h6m4 0h6M4 17h10m4 0h2 M14 7a2 2 0 1 1-4 0 2 2 0 0 1 4 0 M18 17a2 2 0 1 1-4 0 2 2 0 0 1 4 0"
  }

  attr :name, :string, required: true

  def icon(assigns) do
    assigns = assign(assigns, :path, Map.fetch!(@icons, assigns.name))

    ~H"""
    <svg
      class="icon"
      width="20"
      height="20"
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="1.8"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d={@path} />
    </svg>
    """
  end

  attr :title, :string, required: true
  attr :count, :integer, required: true

  def page_heading(assigns) do
    ~H"""
    <div class="page-heading">
      <h1>{@title}</h1><span class="count">{@count}</span>
    </div>
    """
  end

  attr :name, :string, required: true

  def avatar(assigns) do
    [first | rest] = String.split(assigns.name)

    initials =
      [first, List.last(rest)] |> Enum.reject(&is_nil/1) |> Enum.map_join(&String.first/1)

    assigns = assign(assigns, :initials, String.upcase(initials))

    ~H"""
    <span class="avatar" aria-hidden="true">{@initials}</span>
    """
  end

  def member_name(member),
    do: nonblank(member.name) || nonblank(member.phone) || "Membro sem nome"

  defp nonblank(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      text -> text
    end
  end

  defp nonblank(_value), do: nil

  attr :row, :map, required: true

  def standing(assigns) do
    ~H"""
    <span class="standings-place">{@row.place}º<span class="sr-only"> lugar</span></span>
    <bdi class="standings-name">{Rankings.name(@row)}</bdi>
    <span class="standings-score">
      <strong>{@row.score}</strong>
      <span>{if abs(@row.score) == 1, do: "ponto", else: "pontos"}</span>
    </span>
    """
  end

  attr :start, Date, required: true, doc: "the Monday that opens the week"

  def ranking_period(assigns) do
    assigns = assign(assigns, :finish, Date.add(assigns.start, 6))

    ~H"""
    <p class="ranking-period">
      <time datetime={Date.to_iso8601(@start)}>{Calendar.strftime(@start, "%d/%m")}</time>
      a <time datetime={Date.to_iso8601(@finish)}>{Calendar.strftime(@finish, "%d/%m/%Y")}</time>
    </p>
    """
  end

  attr :group, :string, required: true
  slot :inner_block

  def ranking_rules(assigns) do
    ~H"""
    <details id="ranking-rules" class="ranking-rules">
      <summary>Como os pontos são contados</summary>
      <p :if={Policy.live_group?(@group)}>
        No Devs Norte, conversas sobre tecnologia valem 3 pontos. Vagas, encontros e outras
        mensagens da comunidade valem 1 ponto. Um assunto claramente fora de tecnologia e
        da comunidade desconta 1 ponto. Respostas curtas usam as últimas seis mensagens
        dos 15 minutos anteriores. Mensagens de assunto incerto ou sem texto valem 0 pontos.
      </p>
      <p :if={!Policy.live_group?(@group)}>Cada mensagem aprovada vale 1 ponto.</p>
      <p>
        A contagem é semanal, sem limite diário. Mensagens de administradores também contam.
        Mensagens de voz e figurinhas com som ficam fora do ranking.
        A semana começa na segunda-feira, à meia-noite, no horário de Belém.
      </p>
      {render_slot(@inner_block)}
    </details>
    """
  end

  attr :message, :map, required: true

  def evidence(assigns) do
    assigns = assign(assigns, :text, nonblank(assigns.message.text))

    ~H"""
    <div class="evidence">
      <p :if={@text} class="message-text">{@message.text}</p>
      <p :if={!@text && @message.media == []} class="muted">{message_kind(@message.kind)}</p>
      <div :if={@message.media != []} class="media">
        <a
          :for={mm <- @message.media}
          href={~p"/media/#{@message.id}/#{mm.position}"}
          target="_blank"
          rel="noopener noreferrer"
          aria-label={"Abrir imagem #{mm.position + 1} em outra aba"}
        >
          <img
            src={~p"/media/#{@message.id}/#{mm.position}"}
            alt={"Imagem #{mm.position + 1} da mensagem"}
            loading="lazy"
          />
        </a>
      </div>
    </div>
    """
  end

  defp message_kind(:group_status), do: "Status no grupo"
  defp message_kind(:pdf), do: "Documento PDF"
  defp message_kind(:audio), do: "Arquivo de áudio"
  defp message_kind(:voice_note), do: "Mensagem de voz"
  defp message_kind(:sound_sticker), do: "Figurinha com som"
  defp message_kind(:sticker), do: "Figurinha"
  defp message_kind(:image), do: "Imagem"
  defp message_kind(_), do: "Mensagem sem texto"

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
  defp status_label(:executing), do: "em execução"
  defp status_label(:cancelled), do: "cancelada"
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
  def kind_label(:warn_stickers), do: "aviso privado por spam de figurinhas"
  def kind_label(:warn_member), do: "aviso privado de infrações"
  def kind_label(:remove_member), do: "remover membro"

  def category_label(nil), do: "Sem categoria"

  def category_label(category) when is_atom(category),
    do: category_label(Atom.to_string(category))

  def category_label("sound_sticker"), do: "Figurinha com som"
  def category_label("group_status"), do: "Status no grupo"
  def category_label("audio"), do: "Arquivo de áudio"
  def category_label("voice_note"), do: "Mensagem de voz"
  def category_label("piracy"), do: "Pirataria"
  def category_label("sales"), do: "Vendas"
  def category_label("bet"), do: "Apostas"
  def category_label("political"), do: "Política"
  def category_label("conduct"), do: "Conduta"
  def category_label("none"), do: "Sem categoria"
  def category_label(category), do: category

  def confidence_label(value) when value in 0..100, do: "#{value}%"
  def confidence_label("high"), do: "alta"
  def confidence_label("medium"), do: "média"
  def confidence_label("low"), do: "baixa"
  def confidence_label(value), do: value

  def format_time(nil), do: "—"
  def format_time(%DateTime{} = at), do: Calendar.strftime(at, "%d/%m/%Y %H:%M")

  @doc "Portuguese flash text for a context-function error reason."
  def error_message(:forbidden), do: "Seu perfil não permite esta operação."
  def error_message(:already_voided), do: "Este strike já foi anulado."
  def error_message(:not_found), do: "Registro não encontrado."
  def error_message(:already_removed), do: "O membro já foi removido."
  def error_message(:ban_pending), do: "Já existe uma remoção pendente para este membro."
  def error_message(:no_messages), do: "Sem mensagens do membro: não há grupo para a remoção."
  def error_message(:not_in_review), do: "Esta mensagem não está mais em revisão."
  def error_message(:no_category), do: "Selecione uma regra válida para confirmar a infração."
  def error_message(:not_failed), do: "Esta ação não está com falha."
  def error_message(reason), do: "Erro inesperado: #{inspect(reason)}"
end
