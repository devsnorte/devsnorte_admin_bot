defmodule DevsnorteAdminBotWeb.StaticAssetsTest do
  use DevsnorteAdminBotWeb.ConnCase, async: true

  for path <- [
        "/vendor/phoenix/phoenix.min.js",
        "/vendor/phoenix_html/phoenix_html.js",
        "/vendor/phoenix_live_view/phoenix_live_view.min.js",
        "/app.css"
      ] do
    test "serves #{path}", %{conn: conn} do
      assert get(conn, unquote(path)).status == 200
    end
  end

  test "root layout wires up LiveView", %{conn: conn} do
    html = conn |> get("/") |> html_response(200)
    assert html =~ "csrf-token"
    assert html =~ "new LiveView.LiveSocket"
    assert html =~ "/vendor/phoenix_html/phoenix_html.js"
  end
end
