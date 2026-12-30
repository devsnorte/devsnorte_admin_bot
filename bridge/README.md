# wa-bridge

Transport-only sidecar between a WhatsApp group and the Phoenix moderation app. It forwards group messages to Phoenix and executes delete/remove commands coming back. No business logic lives here.

> **WARNING: unofficial client.** This uses [whatsmeow](https://github.com/tulir/whatsmeow), a WhatsApp Web client, not the official Business API. It violates WhatsApp's Terms of Service and the number can be banned at any time. Use a **dedicated number**, never a personal one. That number must be **admin** in every watched group, otherwise delete/remove fail.

## Environment

| Var | Required | Default | Meaning |
|---|---|---|---|
| `PHOENIX_URL` | serve | | Base URL of Phoenix, e.g. `https://app:4443` |
| `BRIDGE_INGEST_KEY`, `BRIDGE_COMMAND_KEY` | serve | | Distinct HMAC keys, at least 32 bytes each |
| `BRIDGE_CA`, `BRIDGE_CERT`, `BRIDGE_KEY` | serve | | Base64 PEM from deploy/bridge-credentials.sh |
| `PORTAL_URL` | no | disabled | Public HTTPS URL including `/infracoes`. Enables the private `/infracoes` command, Portuguese questions about infractions and one-time code replies. |
| `RANKING_URL` | no | disabled | Public HTTPS URL of the member ranking. Enables the private `/ranking` command and one-time code reply. |
| `WATCH_GROUPS` | serve | | Comma-separated group JIDs (`120363...@g.us`) |
| `FFMPEG_PATH` | serve | `ffmpeg` | ffmpeg used to slice animated GIFs and WhatsApp GIFs (mp4) into up to 3 JPEG frames; without it those are forwarded without media. Animated WebP stickers do not need ffmpeg: they are decoded and composited in pure Go (`webpanim.go`; canvas ≤4096x4096, ≤300 frames) |
| `LISTEN_ADDR` | no | `:8090` | Action API listen address |
| `DB_PATH` | no | `/data/wa.db` | whatsmeow SQLite session store (keep on a volume) |

## Subcommands

- `wa-bridge link` pairs via a QR in the terminal (WhatsApp > Linked devices). Exits 0 once paired, or immediately if already linked.
- `wa-bridge groups` prints `JID<TAB>name<TAB>participants<TAB>bot_is_admin` for every joined group. Use it to fill `WATCH_GROUPS`.
- `wa-bridge serve` (default) refuses to start unless linked, then forwards messages and serves the API. SIGINT/SIGTERM shut down gracefully.

## Wire contract

Signature: `hex(HMAC-SHA256(secret, "<unix_ts_seconds>.v2\nPOST\n<path>\n<nonce>\n<idempotency_key>\n<raw_body>"))`, lowercase, in headers `x-bridge-timestamp` and `x-bridge-signature`. Use X-Bridge-Nonce and, for commands only, Idempotency-Key. Receivers reject timestamps outside +-300s.

**Bridge -> Phoenix** `POST {PHOENIX_URL}/bridge/messages`:

Private questions use the signed `portal_code` payload with `intent: "explain"`, the sender's JID, an optional alternate JID and the code hash. Phoenix returns a JSON `explanation` for that account. The bridge matches the question locally and sends the code separately. Ordinary portal commands keep the empty response. Private text and quotes stay out of the group delivery queue.

Portal links require HTTPS and a hostname, without embedded credentials. The bridge ignores forwards, edits, unsafe control characters and requests larger than 1,024 bytes. Both commands and private questions share a 30-second cooldown across the account's known phone and LID identifiers.

```json
{"id":"3EB0A1...","group_jid":"120363...@g.us","sender_jid":"123456@lid",
 "sender_phone":"5591999999999","sender_name":"Fulano","sender_is_admin":false,
 "kind":"text","text":"bom dia","sent_at":"2026-11-03T12:00:00Z","edited":false}
```

- `kind` is `text|image|sticker|sound_sticker|voice_note|audio|group_status|pdf|other`. A WhatsApp audio-sticker wrapper or a sticker with embedded audio is forwarded as `sound_sticker` without downloading media. Voice notes and other audio messages are forwarded as `voice_note` and `audio` without audio data. Native group Status events are forwarded as `group_status`. Captionless PDFs are forwarded as `pdf` with the filename when available. Silent stickers follow the usual image moderation path. `other` includes GIFs and captioned videos or documents.
- **Content-only forwarding:** videos and documents without captions, video notes, contacts, locations, events and new polls also end the sender’s sticker sequence. These posts use `other` without content unless a more specific rule applies. Sender-key-distribution-only parts, protocol messages, reactions and poll updates are dropped. WhatsApp delivers the key-distribution part and the content part of one message id as two separate events; forwarding the first would shadow the second in Phoenix.
- `sender_jid` is normalised (no device part). `sender_phone` is `null` when it cannot be derived (alternate address, then the LID->phone store lookup).
- `sender_is_admin` is `true`/`false`, or **`null` (unknown)** when the group admin list could not be refreshed after expiry or invalidation. Phoenix should treat `null` as "needs human review", not as "not admin".
- `edited` is always present. An edit is forwarded with the edited content under the **original** message id and `edited: true`. `edited_at` carries the protocol edit timestamp at millisecond precision when available. Phoenix ignores older edits. Edits whose original id cannot be found are logged and not forwarded.
- One worker forwards ordinary events and one handles media. Their bounded queues apply backpressure when full.
- SQLite persists prepared group deliveries before POST. Failed deliveries retry up to ten times with backoff. Permanent errors enter quarantine. Check /operations before replaying.

**Phoenix -> Bridge** (signed the same way, 64KB body limit):

- `POST /actions/delete` `{"group_jid","sender_jid","message_id"}`
- `POST /actions/remove` `{"group_jid","jid"}`

Responses: 200 `{"ok":true}`, 400 unwatched group or bad JID, 401 bad signature or replayed signature, 405 wrong method, 413 too big, 502 WhatsApp call failed. A signature can be used once within the timestamp window (SQLite, persistent across restarts). JIDs are normalised (device part stripped) before use.

**Delete is best-effort:** WhatsApp acknowledges a revoke even when the key matches nothing, so a 200 does not prove the message disappeared. Phoenix must pass back exactly the `sender_jid` it received from the bridge, otherwise the revoke silently matches nothing.

**Network exposure:** the API (`:8090`) must only be reachable on the internal Docker network. Do not publish the port; the replay protection and HMAC are not a substitute for network isolation.

`GET /health` (unauthenticated) returns `{"connected":bool,"logged_in":bool}`. `logged_in:false` after a `LoggedOut` event means re-run `link`.

## Build

Requires CGO (go-sqlite3) and Go 1.26+ (whatsmeow's requirement): `go build -o wa-bridge .`
