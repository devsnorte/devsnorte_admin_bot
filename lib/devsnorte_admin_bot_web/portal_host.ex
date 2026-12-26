defmodule DevsnorteAdminBotWeb.PortalHost do
  @moduledoc "Restricts the optional public hostname before the bridge, sockets and router."
  import Plug.Conn

  def restrict(conn) do
    if String.downcase(conn.host) == Application.get_env(:devsnorte_admin_bot, :portal_host) do
      public(conn, conn.method, conn.path_info)
    else
      conn
    end
  end

  defp public(conn, method, []) when method in ["GET", "HEAD"] do
    conn |> put_resp_header("location", "/infracoes") |> send_resp(302, "") |> halt()
  end

  defp public(conn, method, ["infracoes"]) when method in ["GET", "HEAD"], do: conn

  defp public(conn, method, ["infracoes", page])
       when method in ["GET", "HEAD"] and page in ["privacidade", "ranking"],
       do: conn

  defp public(conn, "POST", ["infracoes", action]) when action in ["entrar", "sair"], do: conn
  defp public(conn, "POST", ["infracoes", _, "revisao"]), do: conn

  defp public(conn, method, [css]) when method in ["GET", "HEAD"] do
    if css =~ ~r/\Aapp(-[a-f0-9]+)?\.css\z/, do: conn, else: reject_path(conn)
  end

  defp public(conn, method, ["fonts", font]) when method in ["GET", "HEAD"] do
    if font =~ ~r/\Awork-sans-latin(-[a-f0-9]+)?\.woff2\z/, do: conn, else: reject_path(conn)
  end

  defp public(conn, _, _), do: reject_path(conn)
  defp reject_path(conn), do: conn |> send_resp(404, "") |> halt()
end
