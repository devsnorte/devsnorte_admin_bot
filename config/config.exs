# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :devsnorte_admin_bot,
  ecto_repos: [DevsnorteAdminBot.Repo],
  generators: [timestamp_type: :utc_datetime]

# Configure the endpoint
config :devsnorte_admin_bot, DevsnorteAdminBotWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [json: DevsnorteAdminBotWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: DevsnorteAdminBot.PubSub,
  live_view: [signing_salt: "WUyIztrc"]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Oban on SQLite: the Lite engine defaults to the in-BEAM PG notifier and an
# isolated peer, which is correct for a single-node SQLite deployment.
config :devsnorte_admin_bot, Oban,
  engine: Oban.Engines.Lite,
  notifier: Oban.Notifiers.PG,
  repo: DevsnorteAdminBot.Repo,
  # Deterministic media rules can run while a classifier is waiting on its provider.
  queues: [moderation: 1, media_rules: 1, actions: 1, rankings: 1, ranking_topics: 2]

# Belém is UTC−3. Repeat the check during the morning to recover missed starts.
ranking_hour = 8
config :devsnorte_admin_bot, :ranking_hour, ranking_hour

if config_env() == :prod do
  config :devsnorte_admin_bot, Oban,
    cron: [
      crontab: [
        {"*/5 * * * *", DevsnorteAdminBot.Operations},
        {"@reboot", DevsnorteAdminBot.Privacy.Retention},
        {"@hourly", DevsnorteAdminBot.Privacy.Retention},
        {"*/5 #{ranking_hour + 3}-14 * * *", DevsnorteAdminBot.DailyRanking}
      ]
    ]
end

config :devsnorte_admin_bot, :moderation,
  enforcement: false,
  screen_threshold: 0.2,
  strike_limit: 3,
  strike_window_days: 90

config :devsnorte_admin_bot, :judge,
  provider: :openai,
  providers: [
    openai: [base_url: "https://api.openai.com", model: "gpt-5.4-mini"],
    anthropic: [base_url: "https://api.anthropic.com", model: "claude-haiku-5-5"]
  ],
  req_options: []

config :devsnorte_admin_bot, :bridge, req_options: []

# :disabled trusts everyone as dev@localhost (dev/test only). Prod switches to
# :cloudflare in runtime.exs.
config :devsnorte_admin_bot, :access,
  mode: :disabled,
  team_domain: "your-team.cloudflareaccess.com",
  aud: nil,
  req_options: []

config :phoenix, :filter_parameters, ["password", "portal_code", "appeal"]

config :jev, model: "jev-1.14.0", req_options: [redirect: false]

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
