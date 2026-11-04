## Codebase Overview

This is a WhatsApp group moderation bot for Devs Norte. A Go bridge built on whatsmeow forwards group messages to a Phoenix app. The app screens them with Jev and confirms with an LLM judge (OpenAI or Anthropic). A pure Policy module then decides whether to strike, ban or send the message to review, and Oban workers carry out those actions through the bridge.

**Stack**: Elixir/Phoenix 1.8, SQLite, Oban Lite, LiveView (no asset pipeline), Req and JOSE; Go with whatsmeow and ffmpeg.
**Structure**: `lib/` holds the app (the `Moderation` context plus the web layer), `bridge/` holds the Go sidecar, and `deploy/` holds compose and the runbook.

Project rules are in [AGENTS.md](AGENTS.md). For detailed architecture, see [docs/CODEBASE_MAP.md](docs/CODEBASE_MAP.md).
