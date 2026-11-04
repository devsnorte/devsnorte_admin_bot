defmodule DevsnorteAdminBot.Tyxter do
  @moduledoc """
  Minimal client for the Tyxter Messaging REST API (no official Elixir SDK).

  Contract: https://tyxter.com/docs/openapi.json. Returns `{:ok, body}` on 2xx,
  `{:error, {status, error}}` with Tyxter's error envelope otherwise. Branch on
  `error["code"]`, never on `error["message"]`.
  """

  @device_grant "urn:ietf:params:oauth:grant-type:device_code"

  def sandbox_quickstart, do: request(:get, "/v1/sandbox/quickstart")

  @doc "Simulates a customer text in sandbox (opens the 24h service window)."
  def simulate_inbound(from, to, body) do
    write("/v1/sandbox/inbound-messages", %{
      channel: "whatsapp",
      from: from,
      to: to,
      type: "text",
      text: %{body: body}
    })
  end

  def send_text(sender_id, to_e164, body) do
    write("/v1/messages", %{
      channel: "whatsapp",
      sender: %{type: "whatsapp_phone_number", id: sender_id},
      recipient: %{type: "phone_e164", id: to_e164},
      message: %{type: "text", text: %{body: body}}
    })
  end

  def get_message(id), do: request(:get, "/v1/messages/#{URI.encode(id)}")

  @doc "Starts the device flow for an agent API key. Unauthenticated."
  def create_device_authorization(params),
    do: request(:post, "/v1/agent-api-key-device-authorizations", json: params, auth: false)

  def poll_device_token(device_code) do
    request(:post, "/v1/agent-api-key-device-authorizations/token",
      json: %{grant_type: @device_grant, device_code: device_code},
      auth: false
    )
  end

  # One idempotency key per logical write. Req's transient retries resend the same
  # request (same headers), so a retry reuses the key and can't duplicate the send.
  defp write(path, body) do
    request(:post, path,
      json: body,
      headers: [{"idempotency-key", Ecto.UUID.generate()}],
      retry: :transient
    )
  end

  defp request(method, path, opts \\ []) do
    {auth?, opts} = Keyword.pop(opts, :auth, true)
    opts = if auth?, do: Keyword.put(opts, :auth, {:bearer, api_key!()}), else: opts

    case Req.request([method: method, url: path, base_url: config(:base_url)] ++ opts) do
      {:ok, %Req.Response{status: status, body: body}} when status in 200..299 -> {:ok, body}
      {:ok, %Req.Response{status: status, body: %{"error" => error}}} -> {:error, {status, error}}
      {:ok, %Req.Response{status: status, body: body}} -> {:error, {status, body}}
      {:error, exception} -> {:error, exception}
    end
  end

  defp api_key! do
    config(:api_key) || raise "TYXTER_API_KEY is not set (run `mix tyxter.auth`)"
  end

  defp config(key), do: Application.fetch_env!(:devsnorte_admin_bot, :tyxter)[key]
end
