defmodule DevsnorteAdminBotWeb.HomeLiveTest do
  use DevsnorteAdminBotWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  test "renders heading and admin email", %{conn: conn} do
    {:ok, _view, html} = live(conn, "/")
    assert html =~ "Devs Norte · Moderação"
    assert html =~ "dev@localhost"
  end
end
