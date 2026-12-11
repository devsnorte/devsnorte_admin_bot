defmodule DevsnorteAdminBot.Bridge do
  @moduledoc """
  Phoenix -> wa-bridge client. Requests are signed with the same HMAC as the ingest direction
  (`x-bridge-timestamp`, `x-bridge-signature`). A missing secret raises rather than sending an
  unsigned request.
  """

  alias DevsnorteAdminBot.Signature

  def delete_message(group_jid, sender_jid, message_id) do
    post("/actions/delete", %{
      group_jid: group_jid,
      sender_jid: sender_jid,
      message_id: message_id
    })
  end

  def remove_member(group_jid, jid),
    do: post("/actions/remove", %{group_jid: group_jid, jid: jid})

  def warn_member(group_jid, jid, message_id, text) do
    post("/actions/warn", %{group_jid: group_jid, jid: jid, message_id: message_id, text: text})
  end

  def post_ranking(group_jid, date, text) do
    post("/actions/ranking", %{group_jid: group_jid, date: Date.to_iso8601(date), text: text})
  end

  def health do
    # A health probe must fail fast: no retries, short timeout, so the dashboard
    # banner shows immediately when the bridge is down.
    case Req.get(req(), url: "/health", retry: false, receive_timeout: 2_000) do
      {:ok, %{status: 200, body: body}} -> {:ok, body}
      other -> {:error, other}
    end
  end

  defp post(path, payload) do
    secret = secret!()
    body = Jason.encode!(payload)
    ts = Integer.to_string(System.system_time(:second))

    headers = [
      {"x-bridge-timestamp", ts},
      {"x-bridge-signature", Signature.sign(secret, ts, body)},
      {"content-type", "application/json"}
    ]

    case Req.post(req(), url: path, body: body, headers: headers) do
      {:ok, %{status: 200}} -> :ok
      {:ok, %{status: status, body: body}} -> {:error, {:http, status, body}}
      {:error, exception} -> {:error, exception}
    end
  end

  defp req do
    [base_url: config(:url), receive_timeout: 30_000]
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
