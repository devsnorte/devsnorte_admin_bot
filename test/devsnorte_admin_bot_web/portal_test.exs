defmodule DevsnorteAdminBotWeb.PortalTest do
  use DevsnorteAdminBotWeb.ConnCase, async: false
  import DevsnorteAdminBot.ModerationFixtures
  import Phoenix.LiveViewTest
  alias DevsnorteAdminBot.{Bridge, Moderation, Portal, Rankings, Repo, Signature}
  alias DevsnorteAdminBot.Identity.Membership

  setup {Req.Test, :set_req_test_from_context}

  setup %{conn: conn} do
    id = System.unique_integer([:positive])
    {:ok, conn: %{conn | remote_ip: {127, 0, rem(div(id, 255), 255), rem(id, 255)}}}
  end

  @code "ABCD2345EFGH6789"
  @group "120363@g.us"
  defp issue(owner) do
    hash = Base.encode16(:crypto.hash(:sha256, @code), case: :lower)

    body =
      Jason.encode!(%{
        kind: "portal_code",
        jid: "123@s.whatsapp.net",
        alternate: owner.jid,
        code_hash: hash
      })

    ts = Integer.to_string(System.system_time(:second))
    sig = Signature.sign("bridge_test_secret", ts, body)
    conn = build_conn() |> put_req_header("content-type", "application/json")
    assert post(conn, "/bridge/messages", body).status == 401
    assert :error = Portal.redeem(@code)

    assert conn
           |> put_req_header("x-bridge-timestamp", ts)
           |> put_req_header("x-bridge-signature", sig)
           |> post("/bridge/messages", body)
           |> response(200)
  end

  defp login(conn, owner) do
    issue(owner)
    conn = post(conn, "/infracoes/entrar", %{portal_code: @code})
    assert redirected_to(conn) == "/infracoes"
    assert :error = Portal.redeem(@code)
    conn
  end

  test "public page, session isolation, expiry and logout", %{conn: conn} do
    owner = member()
    infringement(owner, %{reason: "minha ocorrência"})
    other = infringement(member(%{phone: owner.phone}), %{reason: "outra ocorrência"})
    page = get(conn, "/infracoes")
    assert html_response(page, 200) =~ "Peça seu código"
    refute page.resp_body =~ "minha ocorrência"
    refute page.resp_body =~ "LiveSocket"
    assert page.resp_body =~ "_csrf_token"
    assert ["private, no-store"] = get_resp_header(page, "cache-control")
    signed = login(conn, owner)
    html = get(signed, "/infracoes") |> html_response(200)
    refute html =~ "minha ocorrência"
    assert html =~ "Compartilhamento de conteúdo"
    refute html =~ "outra ocorrência"
    refute html =~ "dev@localhost"
    post(signed, "/infracoes/#{other.id}/revisao", %{appeal: "teste"})
    assert Moderation.list_appeals() == []
    post(signed, "/infracoes/sair", %{})
    refute get(signed, "/infracoes").resp_body =~ "minha ocorrência"
    issue(owner)
    Repo.update_all("portal_grants", set: [expires_at: 0])
    assert :error = Portal.redeem(@code)
  end

  test "expired sessions cannot appeal", %{conn: conn} do
    owner = member()
    signed = login(conn, owner)
    assert get(signed, "/infracoes").resp_body =~ "Nenhuma infração"
    item = infringement(owner)
    Repo.update_all("portal_grants", set: [expires_at: 0])
    post(signed, "/infracoes/#{item.id}/revisao", %{appeal: "expirou"})
    assert Moderation.review_count() == 0
    assert get(signed, "/infracoes").resp_body =~ "Peça seu código"
  end

  test "dedicated host serves only member routes and their assets", %{conn: conn} do
    key = :portal_host
    old = Application.get_env(:devsnorte_admin_bot, key)
    on_exit(fn -> Application.put_env(:devsnorte_admin_bot, key, old) end)
    Application.put_env(:devsnorte_admin_bot, key, "portal.example.org")
    public = %{conn | host: "portal.example.org"}
    assert redirected_to(get(public, "/")) == "/infracoes"
    assert get(public, "/infracoes").resp_body =~ ~s(href="/infracoes/privacidade")
    notice = get(public, "/infracoes/privacidade")
    assert html_response(notice, 200) =~ "Privacidade no Devs Norte"
    assert notice.resp_body =~ "em simulação"
    assert get_resp_header(notice, "cache-control") == ["private, no-store"]
    refute notice.resp_body =~ "LiveSocket"
    refute notice.resp_body =~ "portal_code"
    assert post(public, "/infracoes/privacidade", %{}).status == 404
    assert get(public, "/app.css").status == 200
    assert get(public, "/fonts/work-sans-latin.woff2").status == 200

    for path <- ["/review", "/members/1", "/media/a/0", "/live/websocket", "/healthz"] do
      assert get(public, path).status == 404
    end

    assert post(public, "/bridge/messages", %{}).status == 404
    assert get(login(public, member()), "/infracoes").resp_body =~ "Nenhuma infração"
  end

  test "privacy is public, reflects the current policy and never exposes session data", %{
    conn: conn
  } do
    original = DevsnorteAdminBot.Privacy.Retention.enabled?()
    on_exit(fn -> Application.put_env(:devsnorte_admin_bot, :retention_enabled, original) end)
    Application.put_env(:devsnorte_admin_bot, :retention_enabled, true)
    owner = member()
    infringement(owner, %{reason: "ocorrência privada"})
    signed = login(conn, owner)
    assert get(signed, "/infracoes").resp_body =~ ~s(href="/infracoes/privacidade")
    page = get(signed, "/infracoes/privacidade") |> html_response(200)

    for text <- [
          "24 horas",
          "7 dias",
          "120 dias",
          "180 dias",
          "TypeSafe",
          "OpenAI",
          "mesmo dia, no horário de Belém",
          "acima de 85%",
          "Solicitar revisão"
        ] do
      assert page =~ text
    end

    for text <- ["em simulação", owner.jid, owner.name, "ocorrência privada", @code] do
      refute page =~ text
    end
  end

  test "the ranking opens only for current participants of the group", %{conn: conn} do
    ranking = "/infracoes/ranking"
    anonymous = get(conn, ranking)
    assert redirected_to(anonymous) == "/infracoes"
    assert Phoenix.Flash.get(anonymous.assigns.flash, :info) =~ "Entre com seu código"

    owner = member()
    signed = login(conn, owner)

    denied = fn ->
      page = get(signed, ranking)
      assert redirected_to(page) == "/infracoes"
      assert Phoenix.Flash.get(page.assigns.flash, :error) =~ "só para participantes"
    end

    denied.()
    message(owner, %{group_jid: "2@g.us"})
    denied.()

    message(owner, %{sent_at: DateTime.add(DateTime.utc_now(:second), -60)})
    assert get(signed, ranking).status == 200

    {:ok, :removed} = Membership.remove(%{member_id: owner.id, group_jid: @group})
    denied.()

    Membership.restore(owner, @group, DateTime.add(DateTime.utc_now(:second), 1))
    assert get(signed, ranking).status == 200
  end

  test "an identity linked to a member counts as that participant" do
    m = member()
    message(m)
    refute Membership.member?(["999@lid"], @group)
    Membership.observe(m, @group, "999@lid")
    assert Membership.member?(["999@lid"], @group)
    refute Membership.member?([], @group)
  end

  test "the ranking shows this week and all time without exposing members", %{conn: conn} do
    owner = member(%{name: "Dona"})
    monday = Rankings.week_start(DateTime.utc_now()) |> Rankings.day_start()
    point = %{status: :ok, ranking_topic: :community}
    message(owner, point)
    message(member(%{name: "5591987654321"}), point)

    message(
      member(%{name: "Antiga"}),
      Map.put(point, :sent_at, DateTime.add(monday, -1, :day))
    )

    signed = login(conn, owner)
    assert get(signed, "/infracoes").resp_body =~ ~s(href="/infracoes/ranking")
    page = get(signed, "/infracoes/ranking")
    html = html_response(page, 200)
    document = LazyHTML.from_document(html)
    section = &(document |> LazyHTML.query(&1) |> LazyHTML.text())

    for id <- ["#weekly-ranking", "#global-ranking"] do
      assert section.(id) =~ "Dona"
      assert section.(id) =~ "Participante #"
    end

    refute section.("#weekly-ranking") =~ "Antiga"
    assert section.("#global-ranking") =~ "Antiga"
    assert html =~ "Como os pontos são contados"
    refute html =~ "/members/"
    refute html =~ "rank-member"
    refute html =~ "5591987654321"
    refute html =~ "LiveSocket"
    refute html =~ "<script"
    assert get_resp_header(page, "cache-control") == ["private, no-store"]

    assert get(conn, "/infracoes/privacidade").resp_body =~ "rankings semanal e global"
    refute get(conn, "/infracoes").resp_body =~ "/infracoes/ranking"
  end

  test "the dedicated host serves the ranking for reading only", %{conn: conn} do
    key = :portal_host
    old = Application.get_env(:devsnorte_admin_bot, key)
    on_exit(fn -> Application.put_env(:devsnorte_admin_bot, key, old) end)
    Application.put_env(:devsnorte_admin_bot, key, "portal.example.org")
    owner = member()
    message(owner)
    signed = login(%{conn | host: "portal.example.org"}, owner)
    assert get(signed, "/infracoes/ranking").status == 200
    assert post(signed, "/infracoes/ranking", %{}).status == 404
  end

  test "admin access remains separate from the public page", %{conn: conn} do
    original = Application.fetch_env!(:devsnorte_admin_bot, :access)
    on_exit(fn -> Application.put_env(:devsnorte_admin_bot, :access, original) end)
    Application.put_env(:devsnorte_admin_bot, :access, Keyword.put(original, :mode, :cloudflare))
    signed = login(conn, member())
    assert get(signed, "/infracoes").status == 200
    assert get(signed, "/review").status == 403
    assert get(signed, "/media/test/0").status == 403
  end

  for {decision, result} <- [{"void", "Anulada"}, {"uphold", "Infração mantida"}] do
    test "appeal to admin decision #{decision}", %{conn: conn} do
      Req.Test.stub(Bridge, &Req.Test.json(&1, %{"connected" => true, "logged_in" => true}))
      owner = member()
      msg = message(owner)
      item = infringement(owner, %{message_id: msg.id})
      path = "/infracoes/#{item.id}/revisao"
      post(conn, path, %{appeal: "sem login"})
      signed = login(conn, owner)
      post(signed, path, %{appeal: "  "})
      assert Moderation.review_count() == 0
      post(signed, path, %{appeal: "Tenho autorização"})
      post(signed, path, %{appeal: "duplicado"})
      assert Moderation.review_count() == 1
      assert get(signed, "/infracoes").resp_body =~ "Em revisão"
      {:ok, view, html} = live(build_conn(), "/review")
      assert html =~ "Tenho autorização"
      assert html =~ msg.text

      view
      |> element("#appeal-#{item.id} [phx-value-decision='#{unquote(decision)}']")
      |> render_click()

      assert Moderation.review_count() == 0
      assert {:error, :not_in_review} = Moderation.decide_appeal(item.id, "void", "someone")
      assert get(signed, "/infracoes").resp_body =~ unquote(result)
      refute_enqueued(worker: DevsnorteAdminBot.Moderation.ActionWorker)
    end
  end
end
