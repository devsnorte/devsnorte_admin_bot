import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :devsnorte_admin_bot, DevsnorteAdminBot.Repo,
  database: Path.expand("../devsnorte_admin_bot_test.db", __DIR__),
  pool_size: 5,
  queue_target: 1_000,
  pool: Ecto.Adapters.SQL.Sandbox

# LiveView async assigns and Ecto preloads may share a sandbox connection on busy hosts.
config :ex_unit, assert_receive_timeout: 2_000

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :devsnorte_admin_bot, DevsnorteAdminBotWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  server: false

# Print only warnings and errors during test
config :devsnorte_admin_bot, :metering, false
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

config :devsnorte_admin_bot, Oban, testing: :manual
config :devsnorte_admin_bot, :moderation, live_group_jid: "120363@g.us", auto_ban: true

config :devsnorte_admin_bot, :judge,
  providers: [openai: [api_key: "test"], anthropic: [api_key: "test"]],
  req_options: [plug: {Req.Test, DevsnorteAdminBot.Moderation.Judge}, retry: false]

config :devsnorte_admin_bot, :bridge,
  url: "http://bridge.test",
  secret: "bridge_test_secret",
  req_options: [plug: {Req.Test, DevsnorteAdminBot.Bridge}, retry: false]

config :jev, api_key: "test", req_options: [plug: {Req.Test, Jev.HTTP}], max_retries: 0
