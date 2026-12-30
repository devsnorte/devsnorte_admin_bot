# Devs Norte Admin Bot

Bot de moderação do WhatsApp da comunidade Devs Norte. O painel Phoenix permite revisar mensagens, consultar infrações e acompanhar o ranking do grupo.

## Rodar localmente

Com Elixir e Erlang instalados, execute na raiz do projeto

```sh
mix setup
mix phx.server
```

Abra [localhost:4000](http://localhost:4000). O painel local funciona sem conectar o WhatsApp. Mantenha o acesso restrito à sua máquina, pois a autenticação fica desativada em desenvolvimento.

Para receber mensagens, configure a [integração com WhatsApp](bridge/README.md) e as variáveis de [ambiente](.env.example). Comece com `ENFORCEMENT=off` em um grupo de teste. A simulação ainda pode enviar conteúdo aos provedores de IA e gerar custos.

## Minhas infrações

Pergunte ao bot no privado “Por que levei uma infração?” ou “Por que apagaram minha mensagem?”. Ele explica a regra do registro mais recente da sua conta, informa a data no horário de Belém e avisa se já houve revisão. A bridge reconhece a pergunta localmente. O texto da conversa privada fica fora do painel e dos serviços de IA.

Para consultar o histórico, você também pode enviar `/infracoes`. Abra o link da primeira mensagem e cole na página o código que vem sozinho na segunda. O código é de uso único e vale por cinco minutos. A sessão dura 30 minutos e pode ser encerrada em **Sair**.

Escreva diretamente ao bot. Ele ignora mensagens encaminhadas, editadas ou com mais de 1.024 bytes. Espere 30 segundos entre pedidos de código, inclusive se alternar entre infrações e ranking.

A página mostra as infrações vinculadas aos identificadores da conta no WhatsApp. Em **Solicitar revisão**, explique o contexto e envie o pedido. Cada infração aceita um pedido. Acompanhe a decisão voltando à página. Os admins podem manter ou anular a infração em **Revisão**. A anulação não recoloca ninguém no grupo.

Consulte a [configuração do portal](deploy/README.md#portal-do-membro) para habilitar o comando.

## Ranking

Envie `/ranking` no privado do bot. Abra o link da primeira mensagem e cole na página o código da segunda. A página mostra os dez primeiros da semana atual, de segunda a domingo no horário de Belém, e do **Ranking global**, que soma os pontos de todas as semanas. Ela fica em `/placar`, separada de **Minhas infrações**, e pode ter um [domínio próprio](deploy/README.md#portal-do-membro).

Abre a página quem já enviou uma mensagem no Devs Norte e não foi removido pelo bot depois disso. Quem o bot removeu também sai de todos os rankings, inclusive o do painel e o post diário, até enviar uma nova mensagem no grupo. O bot só registra as remoções que ele mesmo faz, então quem sai do grupo por conta própria mantém o acesso e continua nas listas.

## Privacidade

O aviso em `/infracoes/privacidade` é público e dispensa código. Ele explica quais dados o bot recebe, o uso de IA, o ranking, o acesso da moderação e como pedir ajuda. A página reflete a configuração de limpeza da instalação.

Em produção, `RETENTION=on` ativa a [limpeza de conteúdo](lib/devsnorte_admin_bot/privacy/retention.ex) na inicialização e a cada hora. Acompanhe a prévia e a última execução em `/operations`. Consulte os [prazos e exceções](deploy/README.md#retenção-de-conteúdo).

## Como uma mensagem é moderada

1. A integração em Go envia a mensagem ao Phoenix. [Moderation](lib/devsnorte_admin_bot/moderation.ex) registra a entrega no SQLite, verifica sequências de figurinhas e agenda a classificação no Oban.
2. [ModerateWorker](lib/devsnorte_admin_bot/moderation/moderate_worker.ex) aplica as regras diretas de mídia. Para avaliar imagens e textos sinalizados, o bot seleciona até 50 trechos do mesmo grupo desde a meia-noite de Belém. Mantém as 40 falas mais recentes e prioriza, nas demais, termos em comum e mensagens do mesmo autor.
3. [Policy](lib/devsnorte_admin_bot/moderation/policy.ex) só permite exclusão automática por IA quando a confiança estimada supera 85% e há evidência na própria mensagem. Para textos sem imagem, a triagem do texto isolado também precisa sinalizar a mesma regra. As demais suspeitas ficam em **Revisão**, sem infração ou exclusão automática. Vendas e Status do grupo sempre exigem confirmação dos admins.
4. [ReviewFeedback](lib/devsnorte_admin_bot/moderation/review_feedback.ex) pede revisão quando a justificativa é inconclusiva ou a suspeita de aposta não aponta divulgação. Em casos de conduta, também encaminha reações sem palavras e suspeitas de insulto de uma palavra, mesmo com uma menção. Compara as justificativas da IA com as de mensagens dos últimos sete dias que os admins descartaram ou anularam no mesmo grupo, categoria e tipo de mensagem.
5. [ActionWorker](lib/devsnorte_admin_bot/moderation/action_worker.ex) verifica o modo de execução antes de apagar mensagens, enviar avisos ou remover membros.

Antes de chamar a IA, o bot separa textos e legendas com mais de 16 KiB ou com sinais de instruções dirigidas ao modelo. Eles ficam fora do histórico enviado à IA e recebem zero ponto no ranking por assunto. Esses casos e as respostas inválidas da IA vão para **Revisão**. O admin pode descartar o caso ou escolher a regra antes de confirmar. Citar um exemplo de prompt injection numa discussão técnica pode acionar essa revisão.

Se as justificativas apontarem o mesmo contexto de humor, citação, discussão técnica ou notícia, uma correção anterior basta para pedir revisão. Quando os admins aceitam um pedido, a opção de contexto marcada pelo membro também entra nessa comparação local, mesmo se a IA tiver deixado esse detalhe de fora. O texto livre do pedido fica fora da comparação e dos serviços de IA. Para suspeitas de insulto sem contexto em comum, o bot exige três correções anteriores. Essa última regra não se aplica quando a justificativa aponta também ameaça, assédio ou discriminação.

Consulte o [mapa do código](docs/CODEBASE_MAP.md) e o [guia de implantação](deploy/README.md) para mais detalhes.

## Verificar mudanças

```sh
mix precommit
(cd bridge && go test ./...)
```

## Licença

O bot usa a [licença MIT](LICENSE). A fonte Work Sans tem [licença própria](priv/static/fonts/work-sans-LICENSE.txt).
