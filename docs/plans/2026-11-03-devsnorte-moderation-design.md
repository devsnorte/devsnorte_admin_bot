# Devs Norte WhatsApp moderation bot — design

Date: 2026-11-03 · Status: validated, not built

## Goal

Read every message in the Devs Norte WhatsApp group(s), detect violations of the
group rules, and enforce them: instant ban for bets, strikes with automatic removal
for everything else, all visible on an admin dashboard.

### Rules enforced (from the group description)

- Code of conduct: Contributor Covenant 1.4 (pt-BR).
- No paid or pirated books/PDFs/material.
- No political content (memes, images, text).
- "Postou bet = tchau 🫡" — betting content means immediate removal.

## Why not the official API

Tyxter and Meta's Cloud API Groups API both only work with groups a business creates
through the API, capped at 8 participants, and cannot read or join groups created in
the WhatsApp app (verified in both sets of docs on 2026-11-03). The existing community
group is unreachable officially.

**Accepted risk:** the bot uses whatsmeow, an unofficial WhatsApp Web client. This
violates WhatsApp's Terms of Service; Meta can ban the number. Mitigation: a
dedicated admin number, never a personal one.

## Architecture

Two processes on the deployment host, one Docker Compose project:

1. **`wa-bridge`** (Go, whatsmeow). Transport only, no business logic.
   - Linked to the dedicated admin number via QR; session in its own SQLite file.
   - Forwards messages from the configured group JIDs to Phoenix:
     `POST /bridge/messages`, HMAC-signed with a shared secret.
   - Exposes `POST /actions/delete` and `POST /actions/remove` (HMAC-signed) and
     a connection-status endpoint.
   - Can list every group it belongs to, to pick the JIDs to monitor.
2. **`devsnorte_admin_bot`** (Phoenix + SQLite). Classification, policy, dashboard.

Both listen only on the internal Compose network. Only the dashboard is exposed,
through the Cloudflare tunnel behind Cloudflare Access (email OTP, admin allow list).

Prerequisite: the bot number must be a **group admin**.

The Tyxter integration scaffolded earlier is removed (it stays in git history).

## Moderation flow

1. **Ingest.** Insert into `messages` keyed by WhatsApp message id (unique), so
   redeliveries are dropped. Respond immediately; enqueue an Oban job.
2. **Skip admins.** Messages from group admins are stored, never classified.
3. **Jev screen** (TypeSafe, via the `jev` Hex package), one request per message:
   - `category` Choice: `bet` / `piracy` / `political` / `conduct` / `ok`.
   - One Noul per rule.
   - All Nouls below the screen threshold (initially 0.2) and `category == ok` →
     done. Most messages stop here.
4. **Claude confirm** (Haiku 5.5, structured output) for anything Jev flags:
   `violation` (bool), `category`, `confidence` (high/medium/low), `reason_pt`.
5. **Policy** — one pure function, no model calls:
   - `bet` + high confidence → delete message + remove member immediately.
   - Other violation + high confidence → delete message + strike. 3rd strike within
     90 days → remove member.
   - Medium/low confidence → no strike; goes to the review queue.

Models only produce judgments; code decides actions. Raw Jev and Claude answers are
stored per message so thresholds can be retuned against history without new calls.

Strikes older than 90 days stop counting but remain in history.

## Dashboard (LiveView)

- **Members:** name, number, active strikes (90d), total strikes, status.
- **Member detail:** infringement history (text, category, `reason_pt`, date, action);
  admins can delete a strike or ban manually.
- **Review queue:** uncertain cases with Confirm (strike, auto-remove on 3rd) / Dismiss.
- **Activity log:** every bot action.
- Live updates via PubSub. Admin actions record the Cloudflare Access email header.

## Failure handling

- **Jev/Claude down:** Oban retries with backoff. A model failure never counts as `ok`
  and never punishes.
- **Bridge down / WhatsApp refuses action:** action stored as `failed` with the error,
  shown on the dashboard, retried a bounded number of times. The strike stands.
- **WhatsApp session logged out:** bridge reports status; dashboard shows a re-link banner.
- **Kill switch:** `ENFORCEMENT=off` runs the full pipeline but logs "would have…"
  instead of deleting/removing. **First week runs in this mode** to validate the
  classifier on real traffic.

## Testing

- Policy function: unit tests for every branch (bet, 3rd strike, strike outside
  window, medium confidence, admin sender).
- Classifier: `Jev.Test` backend and a stubbed Claude client.
- Eval set: ~30 Portuguese messages (bet spam, piracy, political text, normal chat,
  borderline) run against the live models to pick thresholds. Jev's docs note
  non-English accuracy is lower, so thresholds must come from this set, not defaults.
- Bridge: manual end-to-end check in a test group before deploy.

## v1 scope

Text messages only. Image-only and sticker-only messages are stored, not classified.

## Later

- **Links:** resolve redirects/shorteners and check the final domain (bet sites hide
  behind bit.ly and similar).
- **Images and stickers:** Claude vision, or Jev once its image support is
  production-ready (currently "Dreamer-ready" behind an opt-in header).
