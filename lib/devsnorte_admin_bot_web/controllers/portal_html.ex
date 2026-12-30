defmodule DevsnorteAdminBotWeb.PortalHTML do
  use DevsnorteAdminBotWeb, :html
  import DevsnorteAdminBotWeb.Components
  alias DevsnorteAdminBot.Appeals
  alias DevsnorteAdminBot.Moderation.{Policy, ReviewFeedback}

  attr :signed_in, :boolean, required: true
  attr :page, :string, default: "infracoes"

  defp portal_header(assigns) do
    ~H"""
    <header class="masthead">
      <div class="masthead-inner portal">
        <div class="brand">
          <span class="north-mark" aria-hidden="true"></span>
          <div><strong>Devs Norte</strong><span>Área do membro</span></div>
        </div>
        <.form :if={@signed_in} for={%{}} action={~p"/infracoes/sair"}>
          <input type="hidden" name="page" value={@page} />
          <button class="btn">Sair</button>
          <button class="btn" name="all" value="true">Sair de todos</button>
        </.form>
      </div>
    </header>
    """
  end

  def index(assigns) do
    ~H"""
    <.portal_header signed_in={@items != nil} />
    <main class="container portal">
      <h1>Minhas infrações</h1>
      <p>O bot analisa mensagens do grupo para moderar as conversas e calcular o ranking.
        <.link href={~p"/infracoes/privacidade"}>Veja quais dados usamos e por quanto tempo.</.link>
      </p>
      <.flash_banners flash={@flash} />
      <%= if @items do %>
        <p class="muted">As infrações contam por {Policy.strike_window_days()} dias. Você pode pedir uma revisão por infração.</p>
        <p :if={@items == []} class="empty">Nenhuma infração registrada para este WhatsApp.</p>
        <article :for={item <- @items} class="review-item">
          <header class="record-head">
            <h2>{category_label(item.category)}</h2>
            <span class="badge">{status(item)}</span>
          </header>
          <time datetime={DateTime.to_iso8601(item.inserted_at)}>{Appeals.recorded_at(item.inserted_at)}</time>
          <p>{item.public_reason}</p>
          <p :if={item.appeal_context}><strong>Contexto</strong> · {ReviewFeedback.context_label(item.appeal_context)}</p>
          <p :if={item.appeal} class="evidence"><strong>Seu pedido</strong><br />{item.appeal}</p>
          <p :if={item.response && !item.voided_at}>{item.response}</p>
          <p :if={item.voided_at}>Desculpa pelo engano. Essa infração não conta mais para o limite.</p>
          <details :if={!item.requested && !item.voided_at}>
            <summary>Solicitar revisão</summary>
            <.form for={%{}} action={~p"/infracoes/#{item.id}/revisao"}>
              <div :if={item.category in [:conduct, :bet, :piracy, :political]}>
                <label for={"context-#{item.id}"}>Qual era o contexto? (opcional)</label>
                <select id={"context-#{item.id}"} name="appeal_context">
                  <option value="">Prefiro explicar com minhas palavras</option>
                  {Phoenix.HTML.Form.options_for_select(ReviewFeedback.context_options(), nil)}
                </select>
                <p class="muted">Se os admins anularem a infração, essa opção pode ajudar a identificar casos parecidos para revisão.</p>
              </div>
              <label for={"appeal-#{item.id}"}>O que o bot pode ter entendido errado? Conte aos admins o que estava acontecendo na conversa.</label>
              <textarea id={"appeal-#{item.id}"} name="appeal" rows="4" maxlength="1000" required></textarea>
              <button class="btn">Enviar pedido</button>
            </.form>
          </details>
        </article>
        <.link :if={@cursor} href={~p"/infracoes?#{[antes: @cursor]}"}>Infrações anteriores</.link>
      <% else %>
        <p>Confirme seu WhatsApp para consultar o histórico e pedir uma revisão aos admins.</p>
        <.code_form command="/infracoes" page="infracoes" button="Consultar infrações" />
      <% end %>
    </main>
    """
  end

  attr :flash, :map, required: true

  defp flash_banners(assigns) do
    ~H"""
    <p :if={msg = Phoenix.Flash.get(@flash, :info)} class="banner-ok" role="status">{msg}</p>
    <p :if={msg = Phoenix.Flash.get(@flash, :error)} class="banner-danger" role="alert">{msg}</p>
    """
  end

  attr :command, :string, required: true
  attr :page, :string, required: true
  attr :button, :string, required: true

  defp code_form(assigns) do
    assigns = assign(assigns, :whatsapp, whatsapp_link(assigns.command))

    ~H"""
    <section class="review-item">
      <h2>Peça seu código</h2>
      <p>Envie <strong>{@command}</strong> em uma conversa privada com o bot do Devs Norte. O código vale por 5 minutos.</p>
      <a :if={@whatsapp} href={@whatsapp} target="_blank" rel="noopener noreferrer">Abrir conversa no WhatsApp</a>
      <.form for={%{}} action={~p"/infracoes/entrar"}>
        <input type="hidden" name="page" value={@page} />
        <label for="code">Código de uso único</label>
        <input id="code" name="portal_code" autocomplete="one-time-code" autocapitalize="characters" spellcheck="false" required maxlength="64" />
        <button class="btn">{@button}</button>
      </.form>
    </section>
    """
  end

  defp whatsapp_link(command) do
    phone = Application.get_env(:devsnorte_admin_bot, :bot_phone, "")

    if phone =~ ~r/\A[0-9]{8,15}\z/,
      do: "https://wa.me/#{phone}?#{URI.encode_query(text: command)}"
  end

  def ranking_entry(assigns) do
    ~H"""
    <.portal_header signed_in={@signed_in} page="ranking" />
    <main class="container portal">
      <h1>Ranking do Devs Norte</h1>
      <p>Quem mais pontuou no grupo na semana e no total. O bot calcula os pontos pelas mensagens enviadas.
        <.link href={~p"/infracoes/privacidade"}>Veja quais dados usamos e por quanto tempo.</.link>
      </p>
      <.flash_banners flash={@flash} />
      <p :if={@signed_in} class="banner-warn" role="alert">
        O ranking é só para participantes do Devs Norte. Se você está no grupo, envie uma mensagem lá e atualize esta página.
      </p>
      <.code_form :if={!@signed_in} command="/ranking" page="ranking" button="Ver ranking" />
    </main>
    """
  end

  def ranking(assigns) do
    ~H"""
    <.portal_header signed_in={true} page="ranking" />
    <main class="container portal member-ranking">
      <h1>Ranking do Devs Norte</h1>

      <section id="weekly-ranking" aria-labelledby="weekly-ranking-title">
        <h2 id="weekly-ranking-title">Ranking semanal</h2>
        <.ranking_period start={@start} />
        <p :if={@weekly == []} class="empty">Ninguém pontuou nesta semana.</p>
        <.member_standings
          :if={@weekly != []}
          rows={@weekly}
          label="Até dez participantes com mais pontos na semana"
        />
      </section>

      <section id="global-ranking" aria-labelledby="global-ranking-title">
        <h2 id="global-ranking-title">Ranking global</h2>
        <p class="muted">Soma dos pontos de todas as semanas.</p>
        <p :if={@all_time == []} class="empty">Ninguém pontuou ainda.</p>
        <.member_standings
          :if={@all_time != []}
          rows={@all_time}
          label="Até dez participantes com mais pontos no total"
        />
      </section>

      <.ranking_rules group={@group}>
        <p>
          O ranking global soma os pontos de todas as semanas. Antes de 07/12/2026, cada mensagem
          aprovada valia 1 ponto.
        </p>
      </.ranking_rules>
    </main>
    """
  end

  attr :rows, :list, required: true
  attr :label, :string, required: true

  # Unlike the admin list, rows are not links and carry no member ids.
  defp member_standings(assigns) do
    ~H"""
    <ol class="standings" role="list" aria-label={@label}>
      <li :for={row <- @rows} class={row.place == 1 && "standings-leader"}>
        <div class="standings-row"><.standing row={row} /></div>
      </li>
    </ol>
    """
  end

  def privacy(assigns) do
    ~H"""
    <.portal_header signed_in={false} />
    <main class="container portal privacy">
      <.link href={~p"/infracoes"}>Minhas infrações</.link>
      <h1>Privacidade no Devs Norte</h1>
      <p>
        A moderação do Devs Norte usa um bot no grupo de WhatsApp para aplicar as regras,
        analisar pedidos de revisão e calcular o ranking de participação.
        Mesmo uma mensagem sem infração pode ser armazenada e analisada por inteligência artificial.
      </p>

      <section>
        <h2>O que o bot recebe</h2>
        <p>
          O bot registra o nome de perfil, o identificador do WhatsApp, o telefone quando disponível,
          o grupo, a data, o tipo de mensagem e o conteúdo que recebe, como texto, legenda,
          imagem ou figurinha. Algumas regras usam apenas o tipo de arquivo, como no caso de áudios.
        </p>
        <p>
          Administradores e moderadores com acesso ao painel podem consultar mensagens, mídias,
          infrações e pedidos de revisão. O ranking diário pode mostrar seu nome e sua pontuação no grupo.
          Os rankings semanal e global mostram esses dados na área do membro a quem já enviou
          mensagem no grupo e entra com o código.
        </p>
      </section>

      <section>
        <h2>Como usamos IA</h2>
        <p>
          O Jev da TypeSafe recebe textos para identificar possíveis infrações e classificar assuntos
          para o ranking, inclusive até seis textos anteriores para entender o assunto.
          A {@judge} pode receber mensagens sinalizadas, imagens, figurinhas e
          trechos de até 50 mensagens anteriores do mesmo grupo e do mesmo dia, no horário de Belém.
          O bot prioriza a conversa recente e procura falas anteriores com termos em comum
          ou do mesmo autor.
        </p>
        <p>
          Antes do envio, o bot tenta ocultar e-mails, telefones e identificadores do WhatsApp
          no texto. Nomes, imagens e outros detalhes ainda podem identificar pessoas.
          Evite compartilhar dados sensíveis no grupo.
        </p>
        <p>
          Para apagar uma mensagem automaticamente por decisão da IA, o bot exige confiança
          acima de {Policy.deletion_threshold()}% e evidência na própria mensagem.
          Em textos sem imagem, a triagem da mensagem isolada também precisa apontar a mesma regra.
          Se faltar algum desses sinais, os admins revisam o caso. As regras por tipo de arquivo são separadas.
        </p>
        <p>
          Um exemplo de comando para uma IA pode parecer uma tentativa de interferir na análise.
          Quando o bot identifica esse tipo de texto, ou quando o texto passa de 16 KiB, ele
          encaminha a mensagem aos admins sem aplicar punição automática. O texto fica fora
          do histórico enviado à IA e vale zero ponto no ranking por assunto.
        </p>
        <p>
          O bot compara localmente as justificativas da IA com as de casos que os admins
          descartaram ou anularam no mesmo grupo. Para isso, considera mensagens dos últimos
          sete dias. Se os admins anularem a infração, a opção de contexto que você escolheu
          também pode levar casos parecidos à revisão. O texto do seu pedido fica fora dessa
          comparação e não é enviado à IA.
        </p>
        <p>
          O bot pode registrar infrações, apagar mensagens do grupo e enviar avisos no privado.
          <%= if Policy.enforcement() in [true, :group_rules] and Policy.auto_ban?() do %>
            Pode também remover membros por divulgação de apostas, acúmulo de infrações ou spam de figurinhas.
          <% else %>
            As remoções automáticas de membros estão pausadas.
          <% end %>
        </p>
      </section>

      <section>
        <h2>Por quanto tempo guardamos o conteúdo</h2>
        <p :if={@retention_enabled}>
          A cada hora, o bot verifica os prazos e apaga o conteúdo vencido da base de moderação.
          O prazo começa na última atualização da mensagem no sistema ou na decisão sobre o pedido.
        </p>
        <p :if={!@retention_enabled} class="banner-warn">
          A limpeza automática está desligada. Os prazos abaixo estão em simulação e o conteúdo pode ficar guardado por mais tempo.
        </p>
        <dl>
          <div><dt>Mídias sem infração</dt><dd>{@periods.media_hours} horas</dd></div>
          <div><dt>Textos e avaliações sem infração</dt><dd>{@periods.text_days} dias</dd></div>
          <div><dt>Mensagens, mídias e justificativas de infrações</dt><dd>{@periods.evidence_days} dias</dd></div>
          <div><dt>Pedido de revisão, contexto selecionado e resposta</dt><dd>{@periods.appeal_days} dias</dd></div>
        </dl>
        <p>
          Casos em análise, pedidos abertos e ações pendentes ou com falha ficam protegidos até a resolução.
          O cadastro, os identificadores, as datas, os tipos de mensagem, as pontuações e o histórico de
          decisões permanecem sem prazo automático de exclusão.
        </p>
        <p>
          Esses prazos valem para a base ativa do bot. A limpeza não apaga conversas no WhatsApp,
          cópias de segurança, entregas em quarentena ou dados já enviados aos provedores de IA.
        </p>
      </section>

      <section>
        <h2>Como pedir ajuda ou revisão</h2>
        <p>
          No privado, pergunte ao bot “Por que levei uma infração?” para saber o motivo da última.
          O bot reconhece a pergunta sem enviar o texto da conversa privada ao painel ou à IA.
          Para consultar o histórico, envie <strong>/infracoes</strong>.
          Use o código em <.link href={~p"/infracoes"}>Minhas infrações</.link> e escolha
          <strong>Solicitar revisão</strong>. A equipe de moderação analisa o pedido.
        </p>
        <p>
          Para consultar, corrigir ou pedir a exclusão de dados, entender uma decisão ou saber com quem
          compartilhamos informações, abra os dados do grupo no WhatsApp e fale em particular com
          um administrador do Devs Norte. Não envie códigos de acesso ou documentos no grupo.
        </p>
        <a href="https://www.planalto.gov.br/ccivil_03/_ato2015-2018/lei/l13709compilado.htm#art18">Seus direitos na LGPD, arts. 18 a 20</a>
      </section>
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
