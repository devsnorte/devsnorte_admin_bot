defmodule DevsnorteAdminBotWeb.BridgePlug do
  @moduledoc """
  Receives signed message deliveries from the wa-bridge. Mounted before `Plug.Parsers`
  because the HMAC covers the raw body, which the parsers consume.
  """

  @behaviour Plug

  import Plug.Conn

  alias DevsnorteAdminBot.{Appeals, Moderation, Portal, Signature}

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
           {:ok, result} <- deliver(attrs) do
        reply(conn, result)
      else
        _invalid -> conn |> send_resp(422, "") |> halt()
      end
    else
      conn |> send_resp(401, "") |> halt()
    end
  end

  defp reply(conn, {:explanation, text}) do
    conn
    |> put_resp_header("cache-control", "private, no-store")
    |> put_resp_content_type("application/json")
    |> send_resp(200, Jason.encode!(%{explanation: text}))
    |> halt()
  end

  defp reply(conn, _), do: conn |> send_resp(200, "") |> halt()

  defp deliver(%{"kind" => "portal_code", "intent" => "explain"} = attrs) do
    with {:ok, ids} <- Portal.register(attrs) do
      {:ok, {:explanation, Appeals.explanation(ids)}}
    end
  end

  defp deliver(%{"kind" => "portal_code"} = attrs), do: Portal.register(attrs)

  defp deliver(attrs), do: Moderation.ingest(attrs)

  defp authentic?(conn, raw) do
    with [ts] <- get_req_header(conn, "x-bridge-timestamp"),
         [sig] <- get_req_header(conn, "x-bridge-signature") do
      config = Application.fetch_env!(:devsnorte_admin_bot, :bridge)

      if config[:version] == 2 do
        with true <- conn.scheme == :https and conn.port == config[:port],
             [nonce] <- get_req_header(conn, "x-bridge-nonce"),
             true <- nonce =~ ~r/\A[a-f0-9]{32}\z/,
             envelope = Signature.envelope("/bridge/messages", nonce, "", raw),
             true <-
               Enum.any?(
                 [config[:ingest_key], config[:previous_ingest]],
                 &Signature.valid?(&1, ts, envelope, sig)
               ) do
          match?(
            {1, _},
            DevsnorteAdminBot.Repo.insert_all(
              "bridge_receipts",
              [%{nonce: nonce, expires_at: System.system_time(:second) + 601}],
              on_conflict: :nothing
            )
          )
        else
          _ -> false
        end
      else
        Signature.valid?(config[:secret], ts, raw, sig)
      end
    else
      _ -> false
    end
  end
end
