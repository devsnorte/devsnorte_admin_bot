defmodule DevsnorteAdminBotWeb.AccessAuth do
  @moduledoc """
  Authenticates dashboard admins from the Cloudflare Access JWT.

  The app listens on 127.0.0.1 and is only reachable through a Cloudflare Tunnel
  guarded by an Access application, which adds the signed `cf-access-jwt-assertion`
  header to every request. We verify that JWT ourselves so the app does not trust the
  network path alone.

  Config (`:devsnorte_admin_bot, :access`):

    * `:mode` - `:disabled` (dev/test, always "dev@localhost") or `:cloudflare`
    * `:team_domain` - e.g. `"your-team.cloudflareaccess.com"`
    * `:aud` - the Access application's AUD tag
    * `:req_options` - extra `Req` options for the JWKS fetch (used to stub in tests)
    * `:jwks_refetch_interval_ms` - minimum gap between JWKS fetches (default 60s)

  Used as a plug (HTTP) and as an `on_mount` hook (LiveView websocket mount).
  """

  import Plug.Conn

  require Logger

  @header "cf-access-jwt-assertion"
  @leeway_seconds 60
  @default_refetch_interval_ms 60_000
  @dev_email "dev@localhost"

  def init(opts), do: opts

  def call(conn, _opts) do
    case authenticate(conn) do
      {:ok, email, exp} ->
        conn
        |> assign(:admin_email, email)
        |> put_session(:admin_email, email)
        |> put_session(:admin_exp, exp)

      :error ->
        conn
        |> put_resp_content_type("text/plain")
        |> send_resp(403, "Forbidden")
        |> halt()
    end
  end

  @doc """
  LiveView mount hook. The HTTP request already passed through `call/2`, which put the
  verified email in the signed session; the websocket mount reads it from there.

  If it is missing (or, in `:cloudflare` mode, its token `exp` has passed) we must not mount. LiveView refuses a bare `{:halt, socket}` (it raises
  unless the socket redirects), so we redirect to "/", which re-enters the plug: in
  `:cloudflare` mode that either re-verifies the JWT or answers 403, and in `:disabled`
  mode it sets the session. A loop is only possible if the browser refuses cookies.
  """
  def on_mount(:admin, _params, %{"admin_email" => email} = session, socket)
      when is_binary(email) do
    expiry = session["admin_exp"]

    role = DevsnorteAdminBot.Roles.role(email)

    cond do
      not session_fresh?(expiry) ->
        {:halt, Phoenix.LiveView.redirect(socket, to: "/")}

      role == :reader and socket.view != DevsnorteAdminBotWeb.OperationsLive ->
        {:halt, Phoenix.LiveView.redirect(socket, to: "/operations")}

      true ->
        if is_integer(expiry) and Phoenix.LiveView.connected?(socket) do
          Process.send_after(
            self(),
            :end_admin_session,
            max(1, expiry * 1000 - System.system_time(:millisecond))
          )
        end

        socket =
          socket
          |> Phoenix.Component.assign(admin_email: email, admin_exp: expiry, role: role)
          |> Phoenix.LiveView.attach_hook(:admin_info_expiry, :handle_info, fn message, socket ->
            if message == :end_admin_session or not session_fresh?(socket.assigns.admin_exp),
              do: {:halt, Phoenix.LiveView.redirect(socket, to: "/")},
              else: {:cont, socket}
          end)
          |> Phoenix.LiveView.attach_hook(:admin_expiry, :handle_event, &authorize_event/3)

        {:cont, socket}
    end
  end

  def on_mount(:admin, _params, _session, socket) do
    {:halt, Phoenix.LiveView.redirect(socket, to: "/")}
  end

  defp authorize_event(_event, _params, socket) do
    if session_fresh?(socket.assigns.admin_exp),
      do: {:cont, socket},
      else: {:halt, Phoenix.LiveView.redirect(socket, to: "/")}
  end

  defp session_fresh?(expiry) do
    case Application.fetch_env!(:devsnorte_admin_bot, :access)[:mode] do
      :disabled -> true
      :cloudflare -> is_integer(expiry) and expiry > System.system_time(:second)
      _ -> false
    end
  end

  defp authenticate(conn) do
    config = Application.get_env(:devsnorte_admin_bot, :access, [])

    case config[:mode] do
      :disabled -> {:ok, @dev_email, nil}
      :cloudflare -> authenticate_cloudflare(conn, config)
      _ -> :error
    end
  end

  defp authenticate_cloudflare(conn, config) do
    team_domain = config[:team_domain]
    aud = config[:aud]

    with true <- present?(team_domain) and present?(aud),
         [token] <- get_req_header(conn, @header),
         {:ok, kid} <- peek_kid(token),
         {:ok, jwk} <- fetch_key(team_domain, kid, config),
         {:ok, claims} <- verify(jwk, token),
         :ok <- validate_claims(claims, aud, "https://" <> team_domain),
         email when is_binary(email) and email != "" <- claims["email"] do
      {:ok, email, claims["exp"]}
    else
      _ -> :error
    end
  end

  defp present?(value), do: is_binary(value) and value != ""

  # Only RS256 tokens with a kid get as far as a (possible) JWKS fetch, so garbage and
  # `alg: none` / HS* tokens are rejected without any network traffic.
  defp peek_kid(token) do
    with {:ok, json} <- safe(fn -> JOSE.JWS.peek_protected(token) end),
         {:ok, %{"alg" => "RS256", "kid" => kid}} when is_binary(kid) <-
           Phoenix.json_library().decode(json) do
      {:ok, kid}
    else
      _ -> :error
    end
  end

  defp verify(jwk, token) do
    # verify_strict pins the accepted algorithms, never trusting the token's own alg.
    case safe(fn -> JOSE.JWT.verify_strict(jwk, ["RS256"], token) end) do
      {:ok, {true, %JOSE.JWT{fields: claims}, _jws}} -> {:ok, claims}
      _ -> :error
    end
  end

  defp validate_claims(claims, aud, iss) do
    now = System.system_time(:second)

    with true <- claims["iss"] == iss,
         true <- aud_matches?(claims["aud"], aud),
         exp when is_number(exp) <- claims["exp"],
         true <- exp + @leeway_seconds > now do
      :ok
    else
      _ -> :error
    end
  end

  defp aud_matches?(aud, expected) when is_binary(aud), do: aud == expected
  defp aud_matches?(aud, expected) when is_list(aud), do: expected in aud
  defp aud_matches?(_, _), do: false

  defp safe(fun) do
    {:ok, fun.()}
  rescue
    _ -> :error
  catch
    _, _ -> :error
  end

  ## JWKS cache
  #
  # Cached in :persistent_term as %{keys: [jwk_map], fetched_at: monotonic_ms}. A fetch is
  # attempted when nothing is cached, or when a kid is unknown and the last fetch (successful
  # or not) is older than the refetch interval, so garbage kids cannot hammer Cloudflare.
  # Note: persistent_term writes trigger a global GC, acceptable for a rare, tiny write.

  defp fetch_key(team_domain, kid, config) do
    interval = Keyword.get(config, :jwks_refetch_interval_ms, @default_refetch_interval_ms)
    cache_key = {__MODULE__, :jwks, team_domain}

    case find_key(:persistent_term.get(cache_key, nil), kid) do
      {:ok, _} = found ->
        found

      :error ->
        if refetch_allowed?(:persistent_term.get(cache_key, nil), interval) do
          refetch(cache_key, team_domain, kid, config)
        else
          :error
        end
    end
  end

  defp find_key(nil, _kid), do: :error

  defp find_key(%{keys: keys}, kid) do
    case Enum.find(keys, &(&1["kid"] == kid)) do
      nil -> :error
      key -> safe(fn -> JOSE.JWK.from_map(key) end)
    end
  end

  defp refetch_allowed?(nil, _interval), do: true

  defp refetch_allowed?(%{fetched_at: at}, interval),
    do: System.monotonic_time(:millisecond) - at >= interval

  defp refetch(cache_key, team_domain, kid, config) do
    previous = :persistent_term.get(cache_key, %{keys: []})

    keys =
      case request_jwks(team_domain, config) do
        {:ok, keys} ->
          keys

        :error ->
          Logger.warning("Cloudflare Access: could not fetch JWKS from #{team_domain}")
          previous.keys
      end

    cache = %{keys: keys, fetched_at: System.monotonic_time(:millisecond)}
    :persistent_term.put(cache_key, cache)
    find_key(cache, kid)
  end

  defp request_jwks(team_domain, config) do
    opts =
      Keyword.merge(
        [retry: false, receive_timeout: 5_000],
        Keyword.get(config, :req_options, [])
      )

    case Req.get("https://#{team_domain}/cdn-cgi/access/certs", opts) do
      {:ok, %Req.Response{status: 200, body: %{"keys" => keys}}} when is_list(keys) -> {:ok, keys}
      _ -> :error
    end
  end
end
