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

Envie `/infracoes` no privado do bot. Abra o link da primeira mensagem e cole na página o código que vem sozinho na segunda. O código é de uso único e vale por cinco minutos. A sessão dura 30 minutos e pode ser encerrada em **Sair**.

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
3. [Policy](lib/devsnorte_admin_bot/moderation/policy.ex) só permite exclusão automática por IA quando a confiança estimada supera 85% e há evidência na própria mensagem. As demais suspeitas ficam em **Revisão**, sem infração ou exclusão automática. Vendas e Status do grupo sempre exigem confirmação dos admins.
4. [ReviewFeedback](lib/devsnorte_admin_bot/moderation/review_feedback.ex) encaminha justificativas inconclusivas para revisão. Também compara as justificativas da IA com as de mensagens dos últimos sete dias que os admins descartaram ou anularam no mesmo grupo, categoria e tipo de mensagem. A comparação é local e exclui o texto dos pedidos de revisão.
5. [ActionWorker](lib/devsnorte_admin_bot/moderation/action_worker.ex) verifica o modo de execução antes de apagar mensagens, enviar avisos ou remover membros.

Se as justificativas apontarem o mesmo contexto de humor, citação, discussão técnica ou notícia, uma correção anterior basta para pedir revisão. Para suspeitas de insulto, o bot exige três correções anteriores. Essa última regra não se aplica quando a justificativa aponta também ameaça, assédio ou discriminação.

Consulte o [mapa do código](docs/CODEBASE_MAP.md) e o [guia de implantação](deploy/README.md) para mais detalhes.

## Verificar mudanças

```sh
mix precommit
(cd bridge && go test ./...)
```

## Licença

O bot usa a [licença MIT](LICENSE). A fonte Work Sans tem [licença própria](priv/static/fonts/work-sans-LICENSE.txt).
