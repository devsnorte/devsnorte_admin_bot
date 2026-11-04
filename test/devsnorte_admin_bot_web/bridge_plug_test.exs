defmodule DevsnorteAdminBotWeb.BridgePlugTest do
  use DevsnorteAdminBotWeb.ConnCase, async: false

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
    body = Jason.encode!(payload(%{"text" => String.duplicate("a", 1_100_000)}))
    assert deliver(conn, body).status == 413
  end
end
