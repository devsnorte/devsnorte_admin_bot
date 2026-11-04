defmodule DevsnorteAdminBotWeb.AccessAuth do
  @moduledoc "Admin authentication (placeholder until Cloudflare Access verification)."

  import Plug.Conn

  def init(opts), do: opts

  def call(conn, _opts) do
    email = "dev@localhost"
    conn |> assign(:admin_email, email) |> put_session(:admin_email, email)
  end

  def on_mount(:admin, _params, %{"admin_email" => email}, socket) do
    {:cont, Phoenix.Component.assign(socket, :admin_email, email)}
  end

  def on_mount(:admin, _params, _session, socket), do: {:halt, socket}
end
