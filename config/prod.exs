import Config

# Force using SSL in production. This also sets the "strict-security-transport" header,
# known as HSTS. If you have a health check endpoint, you may want to exclude it below.
# Note `:force_ssl` is required to be set at compile-time.
config :devsnorte_admin_bot, DevsnorteAdminBotWeb.Endpoint,
  cache_static_manifest: "priv/static/cache_manifest.json",
  force_ssl: [
    rewrite_on: [:x_forwarded_proto],
    # TLS ends at Cloudflare; the app port is loopback/compose-internal only. The bridge
    # POSTs plain http to http://app:4000 with no x-forwarded-proto, and a redirect would
    # land on Cloudflare Access's login page (a 200), silently losing every message.
    # Exact paths only, so the rest of the app keeps the https redirect and HSTS.
    exclude: [
      hosts: ["localhost", "127.0.0.1"],
      paths: ["/bridge/messages", "/healthz"]
    ]
  ]

# The app is only reachable over HTTPS (Cloudflare tunnel): mark the session cookie secure.
# Read at compile time by the endpoint's session options.
config :devsnorte_admin_bot, :secure_session_cookie, true

# Do not print debug messages in production
config :logger, level: :info

# Runtime production configuration, including reading
# of environment variables, is done on config/runtime.exs.
