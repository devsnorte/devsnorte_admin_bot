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

# Tyxter Messaging (WhatsApp). API base from https://tyxter.com/.well-known/tyxter.json
config :devsnorte_admin_bot, :tyxter, base_url: "https://api.tyxter.com"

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

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
