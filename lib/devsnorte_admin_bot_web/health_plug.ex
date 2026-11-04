defmodule DevsnorteAdminBotWeb.HealthPlug do
  @moduledoc """
  Unauthenticated liveness probe for the container healthcheck. Mounted in the
  endpoint, ahead of the router, so it bypasses Cloudflare Access. Reveals nothing.
  """

  @behaviour Plug

  import Plug.Conn

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(%Plug.Conn{method: "GET", path_info: ["healthz"]} = conn, _opts) do
    conn |> send_resp(200, "ok") |> halt()
  end

  def call(conn, _opts), do: conn
end
