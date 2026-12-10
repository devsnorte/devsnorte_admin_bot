defmodule DevsnorteAdminBotWeb.AccessAuthTest do
  # async: false — mutates application env and the global JWKS cache.
  use DevsnorteAdminBotWeb.ConnCase, async: false

  alias DevsnorteAdminBotWeb.AccessAuth

  @team "test-team.cloudflareaccess.com"
  @aud "aud-tag-123"
  @cache_key {AccessAuth, :jwks, @team}

  setup do
    original = Application.get_env(:devsnorte_admin_bot, :access)

    Application.put_env(:devsnorte_admin_bot, :access,
      mode: :cloudflare,
      team_domain: @team,
      aud: @aud,
      req_options: [plug: {Req.Test, AccessAuth}, retry: false]
    )

    :persistent_term.erase(@cache_key)

    on_exit(fn ->
      Application.put_env(:devsnorte_admin_bot, :access, original)
      :persistent_term.erase(@cache_key)
    end)

    jwk = JOSE.JWK.generate_key({:rsa, 2048})
    stub_jwks(jwk, "k1")
    {:ok, jwk: jwk}
  end

  defp stub_jwks(jwk, kid) do
    test_pid = self()

    {_, public} = jwk |> JOSE.JWK.to_public() |> JOSE.JWK.to_map()
    public = Map.merge(public, %{"kid" => kid, "alg" => "RS256", "use" => "sig"})

    Req.Test.stub(AccessAuth, fn conn ->
      send(test_pid, :jwks_fetched)
      Req.Test.json(conn, %{"keys" => [public]})
    end)
  end

  defp claims(overrides \\ %{}) do
    Map.merge(
      %{
        "aud" => [@aud],
        "email" => "admin@devsnorte.dev",
        "iss" => "https://#{@team}",
        "exp" => System.system_time(:second) + 300
      },
      overrides
    )
  end

  defp sign(jwk, claims, header \\ %{"alg" => "RS256", "kid" => "k1"}) do
    {_, token} = jwk |> JOSE.JWT.sign(header, claims) |> JOSE.JWS.compact()
    token
  end

  defp request(conn, token) do
    conn = if token, do: put_req_header(conn, "cf-access-jwt-assertion", token), else: conn
    get(conn, "/")
  end

  test "valid token is accepted and the email is assigned and stored in the session", %{
    conn: conn,
    jwk: jwk
  } do
    conn = request(conn, sign(jwk, claims()))

    assert html_response(conn, 200) =~ "admin@devsnorte.dev"
    assert conn.assigns.admin_email == "admin@devsnorte.dev"
    assert get_session(conn, :admin_email) == "admin@devsnorte.dev"
    assert_received :jwks_fetched
  end

  test "the token exp is stored in the session", %{conn: conn, jwk: jwk} do
    exp = System.system_time(:second) + 300
    conn = request(conn, sign(jwk, claims(%{"exp" => exp})))
    assert get_session(conn, :admin_exp) == exp
  end

  describe "on_mount(:admin)" do
    defp mount(session) do
      socket = %Phoenix.LiveView.Socket{private: %{lifecycle: %Phoenix.LiveView.Lifecycle{}}}
      AccessAuth.on_mount(:admin, %{}, session, socket)
    end

    defp session(exp), do: %{"admin_email" => "a@b.c", "admin_exp" => exp}

    test "cloudflare mode mounts while the token has not expired" do
      assert {:cont, socket} = mount(session(System.system_time(:second) + 60))
      assert socket.assigns.admin_email == "a@b.c"
    end

    test "moderation events require a fresh session on an already mounted socket" do
      assert {:cont, socket} = mount(session(System.system_time(:second) + 60))
      assert {:cont, _} = Phoenix.LiveView.Lifecycle.handle_event("retry", %{}, socket)
      expired = Phoenix.Component.assign(socket, :admin_exp, System.system_time(:second) - 1)
      assert {:halt, halted} = Phoenix.LiveView.Lifecycle.handle_event("retry", %{}, expired)
      assert {:redirect, %{to: "/"}} = halted.redirected
    end

    test "cloudflare mode redirects to / once the token has expired" do
      assert {:halt, socket} = mount(session(System.system_time(:second) - 1))
      assert {:redirect, %{to: "/"}} = socket.redirected
    end

    test "cloudflare mode redirects to / when exp is missing (pre-upgrade cookie)" do
      assert {:halt, _} = mount(%{"admin_email" => "a@b.c"})
    end

    test "disabled mode ignores exp" do
      config = Application.get_env(:devsnorte_admin_bot, :access)
      Application.put_env(:devsnorte_admin_bot, :access, Keyword.put(config, :mode, :disabled))

      assert {:cont, _} = mount(%{"admin_email" => "dev@localhost"})
    end
  end

  test "aud may be a plain string", %{conn: conn, jwk: jwk} do
    assert conn |> request(sign(jwk, claims(%{"aud" => @aud}))) |> Map.fetch!(:status) == 200
  end

  test "the JWKS is cached across requests", %{conn: conn, jwk: jwk} do
    token = sign(jwk, claims())
    assert request(conn, token).status == 200
    assert request(conn, token).status == 200

    assert_received :jwks_fetched
    refute_received :jwks_fetched
  end

  test "missing header is rejected without fetching keys", %{conn: conn} do
    conn = request(conn, nil)
    assert response(conn, 403)
    assert conn.halted
    refute_received :jwks_fetched
  end

  test "wrong aud is rejected", %{conn: conn, jwk: jwk} do
    assert request(conn, sign(jwk, claims(%{"aud" => ["other"]}))).status == 403
  end

  test "expired token is rejected", %{conn: conn, jwk: jwk} do
    expired = claims(%{"exp" => System.system_time(:second) - 3_600})
    assert request(conn, sign(jwk, expired)).status == 403
  end

  test "token without exp is rejected", %{conn: conn, jwk: jwk} do
    assert request(conn, sign(jwk, Map.delete(claims(), "exp"))).status == 403
  end

  test "wrong issuer is rejected", %{conn: conn, jwk: jwk} do
    assert request(conn, sign(jwk, claims(%{"iss" => "https://evil.example.com"}))).status == 403
  end

  test "token without email is rejected", %{conn: conn, jwk: jwk} do
    assert request(conn, sign(jwk, Map.delete(claims(), "email"))).status == 403
  end

  test "token signed by a different key is rejected", %{conn: conn} do
    attacker = JOSE.JWK.generate_key({:rsa, 2048})
    assert request(conn, sign(attacker, claims())).status == 403
  end

  test "HS256 token is rejected", %{conn: conn} do
    secret = JOSE.JWK.from_oct("a-shared-secret-of-sufficient-length-000")
    token = sign(secret, claims(), %{"alg" => "HS256", "kid" => "k1"})

    assert request(conn, token).status == 403
    refute_received :jwks_fetched
  end

  test "alg none token is rejected", %{conn: conn} do
    enc = &Base.url_encode64(&1, padding: false)
    header = enc.(~s({"alg":"none","kid":"k1"}))
    payload = enc.(Phoenix.json_library().encode!(claims()))

    assert request(conn, "#{header}.#{payload}.").status == 403
    refute_received :jwks_fetched
  end

  test "garbage token is rejected", %{conn: conn} do
    assert request(conn, "not-a-jwt").status == 403
    refute_received :jwks_fetched
  end

  test "unknown kid is rejected and refetches are rate limited", %{conn: conn, jwk: jwk} do
    token = sign(jwk, claims(), %{"alg" => "RS256", "kid" => "unknown"})

    assert request(conn, token).status == 403
    assert_received :jwks_fetched

    assert request(conn, token).status == 403
    refute_received :jwks_fetched
  end

  test "unknown kid refetches once the interval has passed (key rotation)", %{
    conn: conn,
    jwk: jwk
  } do
    assert request(conn, sign(jwk, claims())).status == 200
    assert_received :jwks_fetched

    rotated = JOSE.JWK.generate_key({:rsa, 2048})
    stub_jwks(rotated, "k2")

    config = Application.get_env(:devsnorte_admin_bot, :access)
    Application.put_env(:devsnorte_admin_bot, :access, [{:jwks_refetch_interval_ms, 0} | config])

    token = sign(rotated, claims(), %{"alg" => "RS256", "kid" => "k2"})
    assert request(conn, token).status == 200
    assert_received :jwks_fetched
    refute_received :jwks_fetched
  end

  @tag :capture_log
  test "failed JWKS fetch fails closed", %{conn: conn, jwk: jwk} do
    Req.Test.stub(AccessAuth, fn conn -> Plug.Conn.send_resp(conn, 500, "boom") end)
    assert request(conn, sign(jwk, claims())).status == 403
  end

  test "missing aud config fails closed", %{conn: conn, jwk: jwk} do
    config = Application.get_env(:devsnorte_admin_bot, :access)
    Application.put_env(:devsnorte_admin_bot, :access, Keyword.put(config, :aud, nil))

    assert request(conn, sign(jwk, claims())).status == 403
  end

  test "disabled mode assigns dev@localhost without any header", %{conn: conn} do
    config = Application.get_env(:devsnorte_admin_bot, :access)
    Application.put_env(:devsnorte_admin_bot, :access, Keyword.put(config, :mode, :disabled))

    conn = request(conn, nil)
    assert conn.assigns.admin_email == "dev@localhost"
    assert get_session(conn, :admin_email) == "dev@localhost"
  end
end
