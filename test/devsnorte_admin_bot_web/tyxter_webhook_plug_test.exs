defmodule DevsnorteAdminBotWeb.TyxterWebhookPlugTest do
  use DevsnorteAdminBotWeb.ConnCase, async: true

  @secret "test_webhook_secret"
  @body ~s({"id":"evt_1","type":"message.received","data":{"id":"msg_1"}})

  defp sign(ts, body),
    do: :crypto.mac(:hmac, :sha256, @secret, "#{ts}.#{body}") |> Base.encode16(case: :lower)

  defp deliver(conn, body, headers) do
    Enum.reduce(headers, conn, fn {k, v}, c -> put_req_header(c, k, v) end)
    |> put_req_header("content-type", "application/json")
    |> post("/webhooks/tyxter", body)
  end

  defp headers(id, ts, sig),
    do: [
      {"tyxter-webhook-id", id},
      {"tyxter-webhook-timestamp", ts},
      {"tyxter-webhook-signature", sig}
    ]

  test "accepts a valid delivery once and dedups the retry", %{conn: conn} do
    ts = Integer.to_string(System.system_time(:second))
    h = headers("wh_1", ts, sign(ts, @body))

    assert deliver(conn, @body, h).status == 200
    assert deliver(build_conn(), @body, h).status == 200

    assert [[1]] =
             DevsnorteAdminBot.Repo.query!("select count(*) from tyxter_webhook_events").rows
  end

  test "rejects a one-byte body change, stale timestamp, and missing headers", %{conn: conn} do
    ts = Integer.to_string(System.system_time(:second))
    sig = sign(ts, @body)
    tampered = String.replace(@body, "msg_1", "msg_2")
    stale = Integer.to_string(System.system_time(:second) - 301)

    assert deliver(conn, tampered, headers("wh_2", ts, sig)).status == 401
    assert deliver(build_conn(), @body, headers("wh_3", stale, sign(stale, @body))).status == 401
    assert deliver(build_conn(), @body, []).status == 401
  end
end
