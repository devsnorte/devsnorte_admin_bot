## Segurança e operação

Gere os certificados em um diretório novo fora do repositório com `deploy/bridge-credentials.sh "$HOME/devsnorte-tls"` (OpenSSL 3+). No Oak, importe `shared.env` nos dois serviços, `app.env` apenas no Phoenix e `bridge.env` apenas na bridge. Mantenha a chave da CA no Mac. Renove os certificados antes de 365 dias. Para migrar de HTTP, pare a bridge, substitua o Phoenix e então a bridge. Nunca monte o mesmo volume em duas máquinas ativas.

Para rodar uma chave HMAC de cada vez, configure a antiga como `BRIDGE_PREVIOUS_INGEST_KEY` no Phoenix ou `BRIDGE_PREVIOUS_COMMAND_KEY` na bridge. Publique o receptor com a nova chave e a anterior, atualize o emissor e remova a anterior depois de verificar as entregas. Nunca reutilize chaves entre direções.

Cloudflare Access controla a entrada. Quem passa pela política recebe administração por padrão. Configure exceções por e-mail em listas separadas por vírgulas. `ACCESS_READERS` permite apenas indicadores e tem prioridade. `ACCESS_MODERATORS` permite revisar sem banir manualmente ou reenviar ações. Antes de ampliar a política do Access, publique as exceções. Configure `PORTAL_PROXY_IP` apenas para um proxy confiável que substitui o cabeçalho CF-Connecting-IP.

Em `/operations`, confira a retenção, falhas e quarentena. O processo periódico limpa credenciais vencidas e nonces. Para estimativas de custo, informe as tarifas `OPENAI_INPUT_USD_PER_MILLION`, `OPENAI_OUTPUT_USD_PER_MILLION` ou as equivalentes com prefixo `ANTHROPIC`. Revise manualmente ações sem confirmação e alertas de reparação antes de repetir qualquer efeito no WhatsApp.

O timer `devsnorte-backup.timer` cria cópias age dos volumes no Oak às 03h30 UTC. O arquivo contém imagens de discos ativos. Verifique a restauração de cada cópia necessária com SQLite quick_check, incluindo os arquivos WAL. A chave de recuperação fica fora do Oak. Nunca versionar diretórios de credenciais.

Para baixar o backup pelo Mac, defina `OAK_SSH_HOST` no ambiente privado que executa `deploy/pull-backup-mac.sh`.

## Retenção de conteúdo

Em produção, defina `RETENTION=on` no Phoenix e publique a versão para aplicar a limpeza ao histórico existente e às novas mensagens. Com outro valor ou sem a variável, o painel exibe apenas a simulação. A opção é independente de `ENFORCEMENT` e `AUTO_BAN`. A pausa das remoções do grupo permanece em vigor no Oak.

O Oban verifica a base na inicialização e a cada hora. O painel `/operations` mostra a quantidade e o tamanho do conteúdo vencido, além da última execução concluída. Cada execução registra apenas um total no histórico de auditoria. A limpeza é irreversível na base ativa. Uma alteração de configuração só vale após reiniciar o Phoenix.

| Conteúdo | Prazo |
| --- | --- |
| Mídias de mensagens liberadas ou ignoradas sem infração | 24 horas |
| Textos, legendas e avaliações dessas mensagens | 7 dias |
| Conteúdo, avaliações e justificativas de mensagens com infração | 120 dias |
| Pedido de revisão, contexto selecionado, cópia antiga e resposta | 180 dias após a decisão |

O prazo das mensagens parte de `messages.updated_at`. A limpeza preserva esse horário. Revisões abertas, classificações incompletas ou com erro e ações pendentes, em execução ou com falha impedem a exclusão do conteúdo associado. Verifique as pendências regularmente. Depois da resolução, o próximo ciclo reavalia os prazos.

Permanecem os cadastros, identificadores, datas, classificações do ranking, decisões e registros de ações. Backups, a fila de entregas da bridge, o WhatsApp e os provedores externos ficam fora da limpeza da base Phoenix. Após uma restauração, confirme a execução da limpeza antes de liberar o painel. O arquivo local de backups precisa de uma política própria.

O aviso público em `/infracoes/privacidade` usa o mesmo domínio do portal e dispensa código. Confira se o túnel permite esse caminho e se `/review` continua inacessível no domínio público.

# Deploy on Oak

The Oak deployment runs Phoenix (`devsnorte-admin-bot`) and the WhatsApp bridge (`devsnorte-wa`) on the private Oak network. The `data` and `session` volumes hold the moderation history and the linked device. Open `/activity` on your dashboard host through Cloudflare Access to follow deletions. Oak uses `ENFORCEMENT=group_rules` for the configured `LIVE_GROUP_JID` only. Deploy Phoenix before the bridge so it understands the new message kinds.

Oak sets `AUTO_BAN=off` in the Phoenix `oak.toml`. Strikes, message deletions, private warnings and explicit admin removals remain active. The worker skips any pending automatic removals it processes during the pause. To resume automatic removals, set `AUTO_BAN=on` (the default when unset) and redeploy Phoenix. Existing strikes and delivered warnings still count within their original windows. The removal rules below apply when automatic removals are enabled.

- Voice notes, audio attachments and sound stickers each incur one strike. Three active strikes from the same group in 90 days trigger removal. A confirmed betting promotion triggers immediate removal.
- Sales and native group Status posts require a permission check in the review panel. Dismiss authorized posts. Check captionless PDFs manually for distribution rights. Known admins are exempt.
- The third consecutive silent sticker from one member triggers one private warning without a strike. The count resets when the member posts a different message type in that group or goes 10 minutes without sending a sticker there. A new sequence of three after successful warning delivery triggers removal for 90 days from delivery. The frequency check is separate from image moderation.
- For each judgment, the bot selects up to 50 earlier excerpts from the same group and calendar day in Belém. It keeps the last 40 and prioritizes shared terms, then the same author, for the remaining slots. Excerpts use local speaker labels and relative times and are limited to 400 characters each.
- Automatic AI penalties require a confidence estimate above 85% and a violation evident in the current message itself. For text without images, Jev must also flag the same category by choice or threshold score. Suspected instructions, oversized texts and invalid verdicts require human review without an automatic strike or deletion. Direct media rules are unchanged.

The weekly leaderboard at `/ranking` is available to signed-in admins. It ranks up to ten participants per group by points earned on eligible messages, with no daily cap. From the week beginning December 7, 2026 in Belém, technical contributions in Devs Norte earn three points, community contributions earn one, unclear contributions earn zero, and a clearly unrelated contribution deducts one. The separate Jev ranking job uses the current text or caption and up to six earlier eligible texts from the same group within 15 minutes. Eligible media without text earn zero. The rollout queues unclassified eligible texts from that week and reuses existing topic decisions. Morning posts recognize only positive daily totals. The week begins on Monday at midnight in Belém. Scores use the stored message history and reflect moderation decisions and edits. Members see the Devs Norte weekly and all-time top ten on their own page, `/placar`. Access takes a portal code plus a message in the group sent since any removal by the bot. Members the bot removed are left out of every leaderboard, including `/ranking` and the morning post, until they post in the group again. That message also makes them active in the dashboard, so the bot can warn or remove them again. Strikes from before the removal still count within their window. The bot does not record people who leave on their own, so they keep access and stay listed. The all-time total uses the weights in force when each message was sent, and points survive the content cleanup. See [Portal do membro](#portal-do-membro) for its hostname and the private `/ranking` command.

At 08:00 Belém time the bot posts yesterday’s five highest-scoring speakers in Devs Norte. Quiet days produce no post. A shorter list is sent when fewer than five people scored. After a morning outage, the scheduler checks every five minutes until noon. Each group and posting date has one saved announcement and one WhatsApp message ID for retries.

Run the following from the project directory on the Oak host. For a new installation, create the two volumes once and store the secrets in Oak first. Protect the dashboard hostname with a Cloudflare Access self-hosted application and an email allow policy before routing DNS to Oak. Set `CF_ACCESS_AUD` to that application's audience tag. Set `PHX_HOST` and `CF_ACCESS_TEAM_DOMAIN` in Oak for your deployment. The app also needs `SECRET_KEY_BASE`, `TYPESAFE_API_KEY` and `OPENAI_API_KEY`. Set the app’s `LIVE_GROUP_JID` to the exact Devs Norte JID before rollout. An unset value disables both Devs Norte media rules. The bridge needs the comma-separated `WATCH_GROUPS`.

```sh
export OAK_API=http://127.0.0.1:7000
# First installation only
oak volumes create devsnorte-admin-bot data 3
oak volumes create devsnorte-wa session 1

# First installation
oak deploy --remote
(cd bridge && oak deploy --remote)
curl -fsS "http://$(oak status devsnorte-admin-bot | awk '$2 == "running" {print $3; exit}'):4000/healthz"
```

For first-time pairing, run `python3 deploy/link-oak.py` in an interactive terminal on the host. Scan the QR from **WhatsApp → Linked devices → Link a device** on the dedicated bot phone. The script restarts the bridge after pairing succeeds. Find its IP with `oak status devsnorte-wa`, then check the bridge in `/operations`. Both `connected` and `logged_in` should be true. The bot account needs admin rights in each watched group to delete messages.

For updates, shut down the guest being replaced and confirm its machine has stopped before redeploying it with its existing volume. Oak can otherwise start two guests on the same SQLite volume during cutover. Then wait until `oak status` no longer lists the old machine. Its address stays reserved until then, so deploying earlier moves the app to another address and breaks the Cloudflare routes, which point to a fixed one. For the private-warning rollout, bring the updated bridge online before starting the updated Phoenix app. Its migration queues the one-time catch-up job. After a bridge rollout, `oak logs devsnorte-wa` reports the watched group name and `bot_admin` when WhatsApp connects.

# Deploy with Docker Compose

Two containers: `app` (Phoenix + SQLite + Oban) and `bridge` (Go, whatsmeow). Only `app` is published, on `127.0.0.1:8097`, and reached through the Cloudflare tunnel behind Cloudflare Access.

> **WARNING: unofficial WhatsApp client.** The bridge uses whatsmeow (WhatsApp Web protocol), not the official API. It violates WhatsApp's Terms of Service and Meta can ban the number at any time. Use a **dedicated number only**, never a personal one. That number must be **admin** in every watched group.

All commands run on the deployment host from `~/devsnorte-admin-bot/deploy` unless stated otherwise.

## 0. Prerequisites

- A dedicated WhatsApp number, with WhatsApp installed on a phone you can hold during step 3.
- The admins' e-mail addresses (Cloudflare Access one-time PIN is sent there).
- Keys: `TYPESAFE_API_KEY`, `OPENAI_API_KEY` (or `ANTHROPIC_API_KEY` with `JUDGE_PROVIDER=anthropic`; optional `JUDGE_MODEL`).
- Hostname, e.g. `moderacao.example.com` (placeholder below as `<host>`).
- A TEST WhatsApp group where the dedicated number is admin, plus one consenting test account in it.

## 1. Copy the repo and create `.env`

```bash
git clone <repo-url> ~/devsnorte-admin-bot
cd ~/devsnorte-admin-bot
cd deploy
cp .env.example .env && chmod 600 .env
./bridge-credentials.sh "$HOME/devsnorte-tls"
ln -s "$HOME/devsnorte-tls" credentials
openssl rand -base64 48     # -> SECRET_KEY_BASE
$EDITOR .env                # set PHX_HOST, TYPESAFE_API_KEY, OPENAI_API_KEY (judge; see JUDGE_PROVIDER/JUDGE_MODEL); leave ENFORCEMENT=off, WATCH_GROUPS and CF_ACCESS_AUD empty for now
```

Check port 8097 is free: `ss -ltn | grep 8097` must print nothing. If taken, change the left side of `127.0.0.1:8097:4000` in `docker-compose.yml` (and the ingress rule in step 6).

Success: `ls -l .env` shows `-rw-------`.

## 2. Build

```bash
docker compose build
```

Success: both `app` and `bridge` finish with `Built`/`naming to ...`. The server is x86_64, so build it there, not on the Mac.

## 3. Link the WhatsApp number

```bash
docker compose run --rm bridge link
```

A QR appears in the terminal. On the dedicated number's phone: WhatsApp > Aparelhos conectados > Conectar um aparelho, scan it.

Success: the command exits 0 after printing a paired message. Running it again exits immediately ("already linked"). The session lives in the `bridge-data` volume.

## 4. Find the group JIDs

```bash
docker compose run --rm bridge groups
```

Output is `JID<TAB>name<TAB>participants<TAB>bot_is_admin`. Pick the JID (`120363...@g.us`) of the **TEST group first**; `bot_is_admin` must be `true`. Put it in `.env`:

```
WATCH_GROUPS=120363XXXXXXXXXXXX@g.us
```

(Comma-separated for several.) Do not add the real Devs Norte group yet.

## 5. Start the stack

```bash
docker compose up -d
docker compose ps
curl -fsS http://127.0.0.1:8097/healthz
```

Success: `app` is `healthy`, `bridge` is `Up`, and curl prints `ok`. If `bridge` is not started, `docker compose logs app` (it waits for `app` to be healthy). The app runs migrations on boot.

## 6. Cloudflare Access, then DNS and tunnel

Order matters: create the Access application **before** DNS, otherwise the host is briefly public.

1. Zero Trust dashboard > Access controls > Applications > Add an application > Self-hosted. Domain `<host>`. Policy: Allow, include the admins' e-mails. Login method: One-time PIN. Save.
2. Open the application > Overview, copy the **Application Audience (AUD) tag** into `.env` as `CF_ACCESS_AUD`, then `docker compose up -d app`.
3. Route DNS. `--config` is mandatory: without it `route dns` ignores the tunnel name and picks the wrong tunnel.
   ```bash
   cloudflared --config ~/.cloudflared/config.yml tunnel route dns --overwrite-dns <tunnel> <host>
   ```
   Success: the printed tunnel id is the selected tunnel ID (compare with `cloudflared --config ~/.cloudflared/config.yml tunnel list`). If not, stop and fix it.
4. Add the ingress rule to `~/.cloudflared/config.yml`, above the catch-all `http_status:404` entry:
   ```yaml
   - hostname: <host>
     service: http://127.0.0.1:8097
   ```
5. Validate (the `--config` flag goes BEFORE `tunnel`):
   ```bash
   cloudflared --config ~/.cloudflared/config.yml tunnel ingress validate
   ```
   Success: `OK`.
6. Restart the cloudflared service on the deployment host.
7. Open `https://<host>` in a browser. Success: Access asks for your e-mail, sends a PIN, then the dashboard loads. A non-listed e-mail must be refused.

## 7. Smoke test (ENFORCEMENT=off, TEST group)

In the test group post: a betting message (e.g. a "bet"/"jogo do tigre" promo), a political joke, and a normal message.

Success: the dashboard (Activity) shows the three outcomes with their classifications and every action as **skipped**; nothing is deleted or removed. If nothing arrives: `docker compose logs -f bridge app`.

## 8. Enforcement test (TEST group, consenting account)

```bash
$EDITOR .env            # ENFORCEMENT=on
docker compose up -d app
```

From the test account, post the bet message. Success: the message is deleted and the account removed from the group (dashboard shows the actions as done). Then restore `ENFORCEMENT=off` and `docker compose up -d app`.

## 9. Go live gradually

1. Add the real group JID to `WATCH_GROUPS` (comma-separated), `docker compose up -d bridge`.
2. Keep `ENFORCEMENT=off` for one week. Review false positives on the dashboard; tune `screen_threshold` (`config/config.exs`) and the prompts; rebuild (`docker compose build app && docker compose up -d app`).
3. Set `LIVE_GROUP_JID` and `ENFORCEMENT=group_rules`, then run `docker compose up -d app`.

## Operations

- **Logs:** `docker compose logs -f bridge`, `docker compose logs -f app`.
- **Status:** `docker compose ps`; bridge liveness (from inside the network only): `docker compose exec app sh -c 'echo "$BRIDGE_CA" | base64 -d | curl --cacert /dev/stdin -fsS https://bridge:8090/health'` returns `{"connected":true,"logged_in":true}`. `logged_in:false` means logged out.
- **Re-link after logout** (phone removed the device, or ban recovery): `docker compose stop bridge && docker compose run --rm bridge link && docker compose up -d bridge`. If link claims already linked but `logged_in:false`, remove the session: `docker compose run --rm --entrypoint rm bridge /data/wa.db` and link again.
- **Backups:** two volumes, `app-data` (moderation DB) and `bridge-data` (WhatsApp session; losing it only requires re-linking). Online SQLite backup of the app DB:
  ```bash
  docker compose exec app sh -c 'ls /data'   # confirm file name
  docker run --rm -v deploy_app-data:/data -v "$PWD":/backup alpine sh -c 'apk add -q sqlite && sqlite3 /data/devsnorte_admin_bot.db ".backup /backup/app-$(date +%F).db"'
  ```
  Or stop the app and copy the volume: `docker compose stop app`, `docker run --rm -v deploy_app-data:/data -v "$PWD":/backup alpine tar czf /backup/app-data.tgz -C /data .`, `docker compose start app`. (Volume names are prefixed with the compose project, check `docker volume ls`.) Keep backups out of git.
- **Update:**
  ```bash
  cd ~/devsnorte-admin-bot && git pull
  cd deploy && docker compose build && docker compose up -d
  ```
  Migrations run on app boot. Verify with `docker compose ps` and `curl -fsS http://127.0.0.1:8097/healthz`.
- **Rollback:** `git checkout <previous-sha>`, `cd deploy && docker compose build && docker compose up -d`. Migrations are not reversed automatically; if the bad release added one, restore the pre-update `app-data` backup first (take one before every update).
- **Emergency stop of enforcement:** set `ENFORCEMENT=off` in `.env`, `docker compose up -d app`. To stop everything: `docker compose stop`.

## Portal do membro

1. Aplique a migração com a nova versão do Phoenix antes de atualizar a bridge.
2. No Oak, use um domínio exclusivo para os membros. Defina `PORTAL_HOST` no Phoenix com o nome do host sem protocolo ou caminho, diferente de `PHX_HOST`. Verifique que esse host retorna 404 para `/review` e `/bridge/messages` antes de adicionar o domínio e o DNS pelo Oak. Mantenha o domínio administrativo protegido pelo Cloudflare Access. Para instalações que compartilham um único domínio, deixe `PORTAL_HOST` vazio e configure exceções públicas apenas para `/infracoes`, `/infracoes/*`, `/placar`, `/app.css`, a versão com digest `/app-*.css` e a fonte Work Sans em `/fonts/`. A página usa formulários HTTP e dispensa acesso a `/live`, `/vendor`, `/media` e `/bridge`. Não armazene as páginas do portal em cache.
3. Opcionalmente, configure `BOT_PHONE` no Phoenix com DDI, DDD e número do bot, só dígitos. Isso habilita o link para abrir a conversa.
4. O ranking dos membros fica em `/placar`, porque `/ranking` é a página do painel. Para dar a ele um domínio próprio, defina `RANKING_HOST` no Phoenix com um host diferente de `PORTAL_HOST` e `PHX_HOST`. Publique o Phoenix com essa variável antes de criar o domínio no túnel, para que ele já nasça restrito às páginas dos membros. A raiz desse domínio abre o ranking. Cada domínio tem a própria sessão, então quem entra em um precisa de outro código para entrar no outro.
5. Na bridge, defina `PORTAL_URL=https://<host>/infracoes` para ativar o comando privado `/infracoes` e as perguntas sobre infrações. Defina `RANKING_URL` para ativar o `/ranking`. Use `https://<host do ranking>` ou, sem domínio próprio, `https://<host>/placar`. Reinicie o serviço. Sem a variável, a bridge ignora o comando correspondente.
6. Se o túnel for gerenciado remotamente, confira também as regras de origem no Cloudflare. Os domínios do portal e do ranking devem encaminhar apenas a raiz, `/placar`, as rotas de `/infracoes`, o CSS e a fonte para o mesmo serviço Phoenix do painel. Preserve as outras rotas do túnel. Após trocar a máquina, confirme que todas as origens apontam para o IP atual no Oak.
7. Em uma janela privada, confira se o formulário abre sem login de admin e se `/review` ainda exige Cloudflare Access. Envie `/infracoes` no privado do bot, entre com o código e confira o histórico. Repita com `/ranking`. Os comandos respondem mesmo com a moderação em simulação.
