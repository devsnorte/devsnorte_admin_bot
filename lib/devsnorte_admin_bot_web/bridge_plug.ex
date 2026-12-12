defmodule DevsnorteAdminBotWeb.BridgePlug do
  @moduledoc """
  Receives signed message deliveries from the wa-bridge. Mounted before `Plug.Parsers`
  because the HMAC covers the raw body, which the parsers consume.
  """

  @behaviour Plug

  import Plug.Conn

  alias DevsnorteAdminBot.{Moderation, Signature}

  # A 5 MiB image is ~6.7 MB as base64, plus the JSON around it.
  @max_body_bytes 8_000_000

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(%Plug.Conn{method: "POST", path_info: ["bridge", "messages"]} = conn, _opts) do
    case read_body(conn, length: @max_body_bytes) do
      {:ok, raw, conn} -> handle(conn, raw)
      {:more, _partial, conn} -> conn |> send_resp(413, "") |> halt()
      {:error, _reason} -> conn |> send_resp(400, "") |> halt()
    end
  end

  def call(conn, _opts), do: conn

  defp handle(conn, raw) do
    if authentic?(conn, raw) do
      with {:ok, %{} = attrs} <- Jason.decode(raw),
           {:ok, _new_or_duplicate} <- deliver(attrs) do
        conn |> send_resp(200, "") |> halt()
      else
        _invalid -> conn |> send_resp(422, "") |> halt()
      end
    else
      conn |> send_resp(401, "") |> halt()
    end
  end

  defp deliver(%{"kind" => "portal_code"} = attrs),
    do: DevsnorteAdminBot.Portal.register(attrs)

  defp deliver(attrs), do: Moderation.ingest(attrs)

  defp authentic?(conn, raw) do
    with [ts] <- get_req_header(conn, "x-bridge-timestamp"),
         [sig] <- get_req_header(conn, "x-bridge-signature") do
      Signature.valid?(secret(), ts, raw, sig)
    else
      _ -> false
    end
  end

  defp secret, do: Application.fetch_env!(:devsnorte_admin_bot, :bridge)[:secret]
end
