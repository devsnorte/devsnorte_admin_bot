defmodule DevsnorteAdminBotWeb.BridgePlugTest do
  use DevsnorteAdminBotWeb.ConnCase, async: false

  import DevsnorteAdminBot.ModerationFixtures
  alias DevsnorteAdminBot.{Appeals, Moderation, Portal}
  alias DevsnorteAdminBot.Moderation.{Member, Message, ModerateWorker}
  alias DevsnorteAdminBot.{Repo, Signature}

  @secret "bridge_test_secret"

  defp payload(overrides \\ %{}) do
    Map.merge(
      %{
        "id" => "3EB0A1",
        "group_jid" => "120363@g.us",
        "sender_jid" => "123456@lid",
        "sender_phone" => "5591999999999",
        "sender_name" => "Fulano",
        "sender_is_admin" => false,
        "kind" => "text",
        "text" => "bom dia",
        "sent_at" => "2026-11-03T12:00:00Z",
        "edited" => false
      },
      overrides
    )
  end

  defp deliver(conn, body, opts \\ []) do
    ts = Keyword.get(opts, :ts, Integer.to_string(System.system_time(:second)))
    sig = Keyword.get(opts, :sig, Signature.sign(@secret, ts, body))

    conn
    |> put_req_header("content-type", "application/json")
    |> put_req_header("x-bridge-timestamp", ts)
    |> put_req_header("x-bridge-signature", sig)
    |> post("/bridge/messages", body)
  end

  test "valid signed delivery is stored and enqueued", %{conn: conn} do
    conn = deliver(conn, Jason.encode!(payload()))
    assert conn.status == 200
    assert Repo.aggregate(Message, :count) == 1
    assert Repo.aggregate(Member, :count) == 1
    assert_enqueued(worker: ModerateWorker)
  end

  test "a signed question returns only the sender's latest public explanation and a usable grant",
       %{conn: conn} do
    owner = member()
    infringement(owner, %{category: :audio})

    infringement(owner, %{
      category: :conduct,
      reason: "Insulto a Fulano, contato particular",
      created_by: "admin@example.org"
    })

    infringement(member(%{phone: owner.phone}), %{category: :bet})
    code = "ABCD2345EFGH6789"

    attrs = %{
      kind: "portal_code",
      jid: "123@s.whatsapp.net",
      alternate: owner.jid,
      code_hash: Base.encode16(:crypto.hash(:sha256, code), case: :lower)
    }

    assert deliver(conn, Jason.encode!(attrs)).resp_body == ""
    body = Jason.encode!(Map.put(attrs, :intent, "explain"))
    assert deliver(conn, body, sig: "wrong").status == 401

    assert deliver(conn, Jason.encode!(Map.merge(attrs, %{intent: "explain", jid: "123@g.us"}))).status ==
             422

    reply = deliver(conn, body)
    assert get_resp_header(reply, "cache-control") == ["private, no-store"]
    assert %{"explanation" => text} = json_response(reply, 200)
    assert text =~ "ofensa a outra pessoa"
    assert text =~ "Posso ter entendido errado"
    assert text =~ "Solicitar revisão"

    for private <- ["Fulano", "admin@example.org", "apostas", "áudio", owner.jid, code],
        do: refute(text =~ private)

    assert {:ok, token} = Portal.redeem(code)
    assert owner.jid in Portal.identities(token)
    [item | _] = Moderation.member_history([owner.jid])
    refute Map.has_key?(item, :reason)
    assert text =~ item.public_reason
    assert Repo.aggregate(Message, :count) == 0
    refute_enqueued(worker: ModerateWorker)
  end

  test "private replies acknowledge missing, expired, pending, upheld and voided cases" do
    owner = member()
    ids = [owner.jid]
    assert Appeals.explanation(ids) =~ "Não encontrei infrações"
    item = infringement(owner, %{category: :voice_note, inserted_at: ~U[2025-01-01 01:30:00Z]})
    text = Appeals.explanation(ids)
    assert text =~ "31/12/2024 às 22:30 (Belém)"
    assert text =~ "mensagens de voz"
    assert text =~ "já expirou"
    assert :ok = Moderation.request_review(ids, item.id, "relato particular")
    text = Appeals.explanation(ids)
    assert text =~ "já está com os admins"
    refute text =~ "Solicitar revisão"
    refute text =~ "relato particular"
    assert :ok = Moderation.decide_appeal(item.id, "uphold", "admin")
    assert Appeals.explanation(ids) =~ "mantiveram a infração"
    assert :ok = Moderation.void_infringement(item.id, "admin")
    text = Appeals.explanation(ids)
    assert text =~ "Desculpa pelo engano"
    assert text =~ "já anularam"
    refute text =~ "mantiveram"
    refute text =~ "Solicitar revisão"
  end

  test "malformed portal requests cannot select accounts, carry text or replace a grant", %{
    conn: conn
  } do
    code = "ABCD2345EFGH6789"

    attrs = %{
      kind: "portal_code",
      jid: "123@lid",
      code_hash: Base.encode16(:crypto.hash(:sha256, code), case: :lower)
    }

    assert deliver(conn, Jason.encode!(attrs)).status == 200

    for invalid <- [
          %{intent: "other"},
          %{intent: "explain", text: "texto privado"},
          %{intent: "explain", member_id: 42},
          %{intent: "explain", alternate: "456@lid"},
          %{intent: "explain", jid: "456@lid"}
        ] do
      assert deliver(conn, Jason.encode!(Map.merge(attrs, invalid))).status == 422
    end

    assert {:ok, token} = Portal.redeem(code)
    assert Portal.identities(token) == ["123@lid"]
  end

  test "redelivery is a 200 and does not enqueue twice", %{conn: conn} do
    body = Jason.encode!(payload())
    assert deliver(conn, body).status == 200
    assert deliver(build_conn(), body).status == 200
    assert Repo.aggregate(Message, :count) == 1
    assert [_one] = all_enqueued(worker: ModerateWorker)
  end

  test "signed edit re-moderates the stored message", %{conn: conn} do
    assert deliver(conn, Jason.encode!(payload())).status == 200
    Message |> Repo.get!("3EB0A1") |> Ecto.Changeset.change(status: :ok) |> Repo.update!()

    body = Jason.encode!(payload(%{"edited" => true, "text" => "aposte agora"}))
    assert deliver(build_conn(), body).status == 200

    assert %Message{status: :pending, text: "aposte agora"} = Repo.get!(Message, "3EB0A1")
    assert [_, _] = all_enqueued(worker: ModerateWorker)
  end

  test "tampered body is rejected", %{conn: conn} do
    body = Jason.encode!(payload())
    ts = Integer.to_string(System.system_time(:second))
    sig = Signature.sign(@secret, ts, body)
    conn = deliver(conn, Jason.encode!(payload(%{"text" => "evil"})), ts: ts, sig: sig)
    assert conn.status == 401
    assert Repo.aggregate(Message, :count) == 0
  end

  test "stale timestamp is rejected", %{conn: conn} do
    body = Jason.encode!(payload())
    ts = Integer.to_string(System.system_time(:second) - 301)
    assert deliver(conn, body, ts: ts).status == 401
  end

  test "missing headers are rejected", %{conn: conn} do
    conn =
      conn
      |> put_req_header("content-type", "application/json")
      |> post("/bridge/messages", Jason.encode!(payload()))

    assert conn.status == 401
  end

  test "correctly signed but invalid payload is a 422", %{conn: conn} do
    conn = deliver(conn, Jason.encode!(Map.delete(payload(), "kind")))
    assert conn.status == 422
    assert Repo.aggregate(Message, :count) == 0
  end

  test "oversized body is a 413", %{conn: conn} do
    body = Jason.encode!(payload(%{"text" => String.duplicate("a", 8_100_000)}))
    assert deliver(conn, body).status == 413
  end

  describe "media" do
    alias DevsnorteAdminBot.Moderation.MessageMedia

    defp media_item(raw), do: %{"mime" => "image/jpeg", "data" => Base.encode64(raw)}

    test "a 5 MiB image (~6.7 MB of base64) is accepted and stored", %{conn: conn} do
      raw = :binary.copy("a", 5 * 1024 * 1024)

      body =
        Jason.encode!(payload(%{"kind" => "image", "text" => nil, "media" => [media_item(raw)]}))

      assert byte_size(body) > 6_000_000

      assert deliver(conn, body).status == 200
      assert [%{data: ^raw}] = Moderation.list_media("3EB0A1")
    end

    test "animated frames are stored in order", %{conn: conn} do
      body =
        Jason.encode!(
          payload(%{"kind" => "sticker", "media" => [media_item("a"), media_item("b")]})
        )

      assert deliver(conn, body).status == 200
      assert [%{data: "a"}, %{data: "b"}] = Moderation.list_media("3EB0A1")
    end

    test "invalid base64 is a 422 and stores nothing", %{conn: conn} do
      bad = [%{"mime" => "image/jpeg", "data" => "%%%"}]
      assert deliver(conn, Jason.encode!(payload(%{"media" => bad}))).status == 422
      assert Repo.aggregate(Message, :count) == 0
      assert Repo.aggregate(MessageMedia, :count) == 0
    end

    test "an unsupported mime is a 422", %{conn: conn} do
      bad = [%{"mime" => "application/pdf", "data" => Base.encode64("x")}]
      assert deliver(conn, Jason.encode!(payload(%{"media" => bad}))).status == 422
    end
  end
end
