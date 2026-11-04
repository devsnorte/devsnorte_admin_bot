defmodule DevsnorteAdminBotWeb.HealthPlugTest do
  use DevsnorteAdminBotWeb.ConnCase, async: true

  test "GET /healthz is 200 ok without Access credentials", %{conn: conn} do
    conn = get(conn, "/healthz")
    assert response(conn, 200) == "ok"
  end

  test "only GET is handled", %{conn: conn} do
    refute post(conn, "/healthz").status == 200
  end
end
