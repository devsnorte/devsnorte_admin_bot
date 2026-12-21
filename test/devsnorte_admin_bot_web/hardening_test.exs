defmodule DevsnorteAdminBotWeb.HardeningTest do
  use DevsnorteAdminBotWeb.ConnCase, async: false
  import Phoenix.LiveViewTest
  import DevsnorteAdminBot.ModerationFixtures
  alias DevsnorteAdminBot.{Bridge, Moderation, Portal, Repo, Privacy.Redactor, Privacy.Retention}

  setup {Req.Test, :set_req_test_from_context}

  setup do
    Req.Test.stub(Bridge, &Req.Test.json(&1, %{"connected" => true, "logged_in" => true}))
    config = Application.get_env(:devsnorte_admin_bot, :roles)
    on_exit(fn -> Application.put_env(:devsnorte_admin_bot, :roles, config) end)
    :ok
  end

  test "reader only sees aggregates, moderators cannot ban or retry", %{conn: conn} do
    Application.put_env(:devsnorte_admin_bot, :roles,
      readers: ["dev@localhost"],
      moderators: ["mod"]
    )

    assert {:error, {:redirect, %{to: "/operations"}}} = live(conn, "/review")
    assert {:ok, _, html} = live(conn, "/operations")
    assert html =~ "Simulação de retenção"
    assert {:error, :forbidden} = Moderation.void_infringement(1, "dev@localhost")
    assert {:error, :forbidden} = Moderation.ban_member(1, "mod")
    assert {:error, :forbidden} = Moderation.retry_action(1, "mod")
  end

  test "void cancels queued threshold removal but preserves manual actions" do
    m = member()

    strikes =
      for _ <- 1..3 do
        msg = message(m)
        infringement(m, %{message_id: msg.id})
      end

    first = hd(strikes)
    third = List.last(strikes)

    automatic =
      action(m, %{source: :verdict, infringement_id: third.id, message_id: third.message_id})

    manual = action(m)

    delete =
      action(m, %{
        kind: :delete_message,
        source: :verdict,
        infringement_id: first.id,
        message_id: first.message_id
      })

    assert :ok = Moderation.request_review([m.jid], to_string(first.id), "teste")
    assert :ok = Moderation.decide_appeal(first.id, "void", "admin")
    assert Repo.reload!(automatic).status == :cancelled
    assert Repo.reload!(manual).status == :pending
    assert Repo.reload!(delete).status == :cancelled

    assert :ok =
             perform_job(DevsnorteAdminBot.Moderation.ActionWorker, %{action_id: automatic.id})

    assert {:error, :not_failed} = Moderation.retry_action(automatic.id, "admin")
  end

  test "retention preview is read-only and preserves open requests" do
    m = member()
    old = DateTime.add(DateTime.utc_now(:second), -200, :day)
    msg = message(m, %{updated_at: old, status: :violation})
    i = infringement(m, %{message_id: msg.id})
    assert :ok = Moderation.request_review([m.jid], to_string(i.id), "pedido")
    assert {_, {0, 0}} = Enum.at(Retention.preview(), 2)
    assert :ok = Moderation.decide_appeal(i.id, "uphold", "admin")
    assert {_, {1, _}} = Enum.at(Retention.preview(), 2)
    assert Repo.reload!(msg).text == msg.text

    assert Redactor.clean("email a@b.com telefone +55 91 99999-9999") ==
             "email [email] telefone [contato]"
  end

  test "operations reports the latest cleanup without leaking content", %{conn: conn} do
    original = Retention.enabled?()
    on_exit(fn -> Application.put_env(:devsnorte_admin_bot, :retention_enabled, original) end)
    Application.put_env(:devsnorte_admin_bot, :retention_enabled, true)

    message(member(), %{
      status: :ok,
      updated_at: DateTime.add(DateTime.utc_now(:second), -8, :day),
      text: "texto sensível"
    })

    assert :ok = perform_job(Retention, %{})
    assert {:ok, _, html} = live(conn, "/operations")
    assert html =~ "Limpeza automática de conteúdo"
    assert html =~ "Última limpeza"
    refute html =~ "texto sensível"
    refute html =~ "Simulação de retenção"
  end

  test "codes are superseded and sessions revocable" do
    issue = fn code ->
      Portal.register(%{
        "code_hash" => Base.encode16(:crypto.hash(:sha256, code), case: :lower),
        "jid" => "123@lid"
      })
    end

    issue.("A")
    issue.("B")
    assert :error = Portal.redeem("A")
    assert {:ok, one} = Portal.redeem("B")
    issue.("C")
    {:ok, two} = Portal.redeem("C")
    Portal.logout_all(one)
    assert Portal.identities(two) == []
  end

  test "login rate limit precedes the database", %{conn: conn} do
    conn = %{conn | remote_ip: {192, 0, 2, 13}}

    for _ <- 1..10,
        do: assert(post(conn, "/infracoes/entrar", %{portal_code: "invalid"}).status == 302)

    assert post(conn, "/infracoes/entrar", %{}).status == 429
  end

  test "bridge v2 rejects a repeated nonce and binds delivery to its endpoint", %{conn: conn} do
    original = Application.fetch_env!(:devsnorte_admin_bot, :bridge)
    on_exit(fn -> Application.put_env(:devsnorte_admin_bot, :bridge, original) end)
    key = "test-inbound"

    Application.put_env(
      :devsnorte_admin_bot,
      :bridge,
      Keyword.merge(original, version: 2, ingest_key: key, port: 4443)
    )

    body =
      Jason.encode!(%{kind: "portal_code", jid: "12@lid", code_hash: String.duplicate("a", 64)})

    ts = to_string(System.system_time(:second))
    nonce = String.duplicate("b", 32)

    send_request = fn path ->
      payload = DevsnorteAdminBot.Signature.envelope(path, nonce, "", body)
      signature = DevsnorteAdminBot.Signature.sign(key, ts, payload)

      %{conn | scheme: :https, port: 4443}
      |> put_req_header("content-type", "application/json")
      |> put_req_header("x-bridge-timestamp", ts)
      |> put_req_header("x-bridge-nonce", nonce)
      |> put_req_header("x-bridge-signature", signature)
      |> post("https://localhost:4443/bridge/messages", body)
    end

    assert send_request.("/other").status == 401
    assert send_request.("/bridge/messages").status == 200
    assert send_request.("/bridge/messages").status == 401
  end

  test "removal and messaging identities are scoped independently" do
    m = member()
    alias DevsnorteAdminBot.Identity.Membership
    Membership.observe(m, "one@g.us", "123@s.whatsapp.net")
    Membership.observe(m, "two@g.us", nil)
    Membership.remove(%{member_id: m.id, group_jid: "one@g.us"})
    assert Membership.removed?(m.id, "one@g.us")
    refute Membership.removed?(m.id, "two@g.us")
    assert Membership.canonical("123@s.whatsapp.net", nil) == m.jid
  end
end
