import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/devsnorte_admin_bot start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :devsnorte_admin_bot, DevsnorteAdminBotWeb.Endpoint, server: true
end

config :devsnorte_admin_bot, DevsnorteAdminBotWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

# Local sessions expire when the BEAM restarts. Production requires a persistent key.
if config_env() in [:test, :dev] do
  config :devsnorte_admin_bot, DevsnorteAdminBotWeb.Endpoint,
    secret_key_base: Base.encode64(:crypto.strong_rand_bytes(64))
end

# Secrets come from the environment (.env via direnv locally). Never commit them.
prices = fn prefix ->
  with {input, ""} <- Float.parse(System.get_env(prefix <> "_INPUT_USD_PER_MILLION", "")),
       {output, ""} <- Float.parse(System.get_env(prefix <> "_OUTPUT_USD_PER_MILLION", "")),
       do: {input, output}
end

config :devsnorte_admin_bot, :prices, openai: prices.("OPENAI"), anthropic: prices.("ANTHROPIC")

emails = fn key ->
  System.get_env(key, "")
  |> String.downcase()
  |> String.split(",", trim: true)
  |> Enum.map(&String.trim/1)
end

config :devsnorte_admin_bot, :roles,
  readers: emails.("ACCESS_READERS"),
  moderators: emails.("ACCESS_MODERATORS")

config :devsnorte_admin_bot, :trusted_proxy, System.get_env("PORTAL_PROXY_IP")
config :devsnorte_admin_bot, :portal_host, System.get_env("PORTAL_HOST")
config :devsnorte_admin_bot, :ranking_host, System.get_env("RANKING_HOST")
config :devsnorte_admin_bot, :bot_phone, System.get_env("BOT_PHONE", "")

if config_env() != :test do
  enforcement =
    case System.get_env("ENFORCEMENT") do
      "on" -> true
      "sound_stickers" -> :sound_stickers
      "group_rules" -> :group_rules
      "group_media" -> :group_media
      _ -> false
    end

  config :devsnorte_admin_bot, :moderation,
    enforcement: enforcement,
    auto_ban: System.get_env("AUTO_BAN", "on") == "on",
    live_group_jid: String.trim(System.get_env("LIVE_GROUP_JID", ""))

  judge_provider =
    case System.get_env("JUDGE_PROVIDER", "openai") do
      "openai" -> :openai
      "anthropic" -> :anthropic
      other -> raise "JUDGE_PROVIDER must be \"openai\" or \"anthropic\", got: #{inspect(other)}"
    end

  judge_model = String.trim(System.get_env("JUDGE_MODEL", ""))

  config :devsnorte_admin_bot, :judge,
    provider: judge_provider,
    providers: [
      openai: [api_key: System.get_env("OPENAI_API_KEY")],
      anthropic: [api_key: System.get_env("ANTHROPIC_API_KEY")]
    ]

  if judge_model != "" do
    config :devsnorte_admin_bot, :judge, providers: [{judge_provider, [model: judge_model]}]
  end

  config :devsnorte_admin_bot, :bridge,
    url: System.get_env("BRIDGE_URL", "http://localhost:8090"),
    secret: System.get_env("BRIDGE_SECRET")

  config :jev, api_key: System.get_env("TYPESAFE_API_KEY")
end

if config_env() == :prod or System.get_env("BRIDGE_COMMAND_KEY") do
  ingest = System.fetch_env!("BRIDGE_INGEST_KEY")
  command = System.fetch_env!("BRIDGE_COMMAND_KEY")
  url = System.fetch_env!("BRIDGE_URL")

  if byte_size(ingest) < 32 or byte_size(command) < 32 or ingest == command or
       URI.parse(url).scheme != "https",
     do: raise("Distinct bridge keys and HTTPS are required")

  pem = fn name ->
    [entry] = System.fetch_env!(name) |> Base.decode64!() |> :public_key.pem_decode()
    entry
  end

  {:Certificate, ca, _} = pem.("BRIDGE_CA")
  {:Certificate, cert, _} = pem.("PHOENIX_INTERNAL_CERT")
  {type, key, _} = pem.("PHOENIX_INTERNAL_KEY")

  config :devsnorte_admin_bot, :bridge,
    version: 2,
    url: url,
    secret: command,
    ingest_key: ingest,
    previous_ingest: System.get_env("BRIDGE_PREVIOUS_INGEST_KEY"),
    port: 4443,
    req_options: [connect_options: [transport_opts: [cacerts: [ca], verify: :verify_peer]]]

  config :devsnorte_admin_bot, DevsnorteAdminBotWeb.Endpoint,
    https: [
      port: 4443,
      ip: {0, 0, 0, 0},
      thousand_island_options: [transport_options: [cert: cert, key: {type, key}]]
    ]
end

if config_env() == :prod do
  config :devsnorte_admin_bot, :retention_enabled, System.get_env("RETENTION") == "on"

  database_path =
    System.get_env("DATABASE_PATH") ||
      raise """
      environment variable DATABASE_PATH is missing.
      For example: /etc/devsnorte_admin_bot/devsnorte_admin_bot.db
      """

  config :devsnorte_admin_bot, DevsnorteAdminBot.Repo,
    database: database_path,
    secure_delete: :on,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "5")

  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  config :devsnorte_admin_bot, :access,
    mode: :cloudflare,
    team_domain: System.fetch_env!("CF_ACCESS_TEAM_DOMAIN"),
    aud:
      System.get_env("CF_ACCESS_AUD") ||
        raise("""
        environment variable CF_ACCESS_AUD is missing.
        It is the Application Audience (AUD) tag of the Cloudflare Access application
        (Zero Trust dashboard > Access > Applications > your app > Overview).
        """)

  host = System.get_env("PHX_HOST") || "example.com"

  config :devsnorte_admin_bot, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :devsnorte_admin_bot, DevsnorteAdminBotWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://bandit.hexdocs.pm/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :devsnorte_admin_bot, DevsnorteAdminBotWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://plug.hexdocs.pm/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :devsnorte_admin_bot, DevsnorteAdminBotWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.
end
