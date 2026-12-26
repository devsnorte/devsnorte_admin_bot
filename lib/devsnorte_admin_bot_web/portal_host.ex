defmodule DevsnorteAdminBotWeb.PortalHost do
  @moduledoc """
  Restricts the optional public hostnames (portal and ranking) before the bridge, sockets and
  router. Both serve the same member routes; they differ only in where `/` leads.
  """
  import Plug.Conn

  def restrict(conn) do
    case root(String.downcase(conn.host)) do
      nil ->
        conn

      root when conn.path_info == [] and conn.method in ["GET", "HEAD"] ->
        conn |> put_resp_header("location", root) |> send_resp(302, "") |> halt()

      _ ->
        public(conn, conn.method, conn.path_info)
    end
  end

  defp root(host) do
    cond do
      host == Application.get_env(:devsnorte_admin_bot, :portal_host) -> "/infracoes"
      host == Application.get_env(:devsnorte_admin_bot, :ranking_host) -> "/placar"
      true -> nil
    end
  end

  defp public(conn, method, [page])
       when method in ["GET", "HEAD"] and page in ["infracoes", "placar"],
       do: conn

  defp public(conn, method, ["infracoes", "privacidade"]) when method in ["GET", "HEAD"], do: conn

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
