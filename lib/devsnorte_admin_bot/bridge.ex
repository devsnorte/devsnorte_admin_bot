defmodule DevsnorteAdminBot.Bridge do
  @moduledoc """
  Phoenix -> wa-bridge client. Production requests are signed with a separate command key
  (`x-bridge-timestamp`, `x-bridge-signature`). A missing secret raises rather than sending an
  unsigned request.
  """

  alias DevsnorteAdminBot.Signature

  def delete_message(group_jid, sender_jid, message_id, id \\ nil) do
    post(
      "/actions/delete",
      %{
        group_jid: group_jid,
        sender_jid: sender_jid,
        message_id: message_id
      },
      id
    )
  end

  def remove_member(group_jid, jid, id \\ nil),
    do: post("/actions/remove", %{group_jid: group_jid, jid: jid}, id)

  def warn_member(group_jid, jid, message_id, text, id \\ nil) do
    post(
      "/actions/warn",
      %{group_jid: group_jid, jid: jid, message_id: message_id, text: text},
      id
    )
  end

  def post_ranking(group_jid, date, text) do
    post(
      "/actions/ranking",
      %{group_jid: group_jid, date: Date.to_iso8601(date), text: text},
      nil
    )
  end

  def health do
    # A health probe must fail fast: no retries, short timeout, so the dashboard
    # banner shows immediately when the bridge is down.
    case Req.get(req(), url: "/health", retry: false, receive_timeout: 2_000) do
      {:ok, %{status: 200, body: body}} -> {:ok, body}
      other -> {:error, other}
    end
  end

  defp post(path, payload, id) do
    secret = secret!()
    body = Jason.encode!(payload)
    ts = Integer.to_string(System.system_time(:second))

    nonce = Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)

    key =
      Base.encode16(:crypto.hash(:sha256, [path, ".", if(id, do: to_string(id), else: body)]),
        case: :lower
      )

    signed = if config(:version) == 2, do: Signature.envelope(path, nonce, key, body), else: body

    headers = [
      {"x-bridge-nonce", nonce},
      {"idempotency-key", key},
      {"x-bridge-timestamp", ts},
      {"x-bridge-signature", Signature.sign(secret, ts, signed)},
      {"content-type", "application/json"}
    ]

    case Req.post(req(), url: path, body: body, headers: headers) do
      {:ok, %{status: 200}} -> :ok
      {:ok, %{status: status, body: body}} -> {:error, {:http, status, body}}
      {:error, exception} -> {:error, exception}
    end
  end

  defp req do
    [base_url: config(:url), receive_timeout: 35_000, redirect: false, retry: false]
    |> Keyword.merge(config(:req_options) || [])
    |> Req.new()
  end

  defp secret! do
    case config(:secret) do
      secret when is_binary(secret) and secret != "" ->
        secret

      _ ->
        raise "bridge secret is not configured (BRIDGE_SECRET); refusing to send unsigned request"
    end
  end

  defp config(key), do: Application.fetch_env!(:devsnorte_admin_bot, :bridge)[key]
end
