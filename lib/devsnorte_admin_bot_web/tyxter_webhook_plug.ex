defmodule DevsnorteAdminBotWeb.TyxterWebhookPlug do
  @moduledoc """
  Receives Tyxter webhooks at `POST /webhooks/tyxter`.

  Mounted in the endpoint before `Plug.Parsers` so the signature is checked
  against the exact raw body. Every other request passes through untouched.
  """

  import Plug.Conn
  alias DevsnorteAdminBot.Tyxter.Webhook

  @max_body 1_000_000

  def init(opts), do: opts

  def call(%Plug.Conn{method: "POST", path_info: ["webhooks", "tyxter"]} = conn, _opts) do
    secret = Application.fetch_env!(:devsnorte_admin_bot, :tyxter)[:webhook_secret]

    with {:ok, raw, conn} <- read_body(conn, length: @max_body),
         [id] <- get_req_header(conn, "tyxter-webhook-id"),
         [ts] <- get_req_header(conn, "tyxter-webhook-timestamp"),
         [sig] <- get_req_header(conn, "tyxter-webhook-signature"),
         true <- Webhook.valid_signature?(secret, ts, raw, sig) do
      Webhook.record(id, Jason.decode!(raw), raw)
      conn |> send_resp(200, "") |> halt()
    else
      {:more, _partial, conn} -> conn |> send_resp(413, "") |> halt()
      _ -> conn |> send_resp(401, "") |> halt()
    end
  end

  def call(conn, _opts), do: conn
end
