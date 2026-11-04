defmodule DevsnorteAdminBot.BridgeTest do
  use ExUnit.Case, async: false

  alias DevsnorteAdminBot.Bridge

  test "health returns the decoded body on 200" do
    Req.Test.stub(Bridge, fn conn -> Req.Test.json(conn, %{"connected" => true}) end)
    assert {:ok, %{"connected" => true}} = Bridge.health()
  end

  test "health is an error on a non-200" do
    Req.Test.stub(Bridge, fn conn -> Plug.Conn.send_resp(conn, 503, "down") end)
    assert {:error, _} = Bridge.health()
  end

  test "a missing secret raises instead of sending an unsigned request" do
    original = Application.fetch_env!(:devsnorte_admin_bot, :bridge)
    on_exit(fn -> Application.put_env(:devsnorte_admin_bot, :bridge, original) end)
    Application.put_env(:devsnorte_admin_bot, :bridge, Keyword.put(original, :secret, nil))

    Req.Test.stub(Bridge, fn _conn -> flunk("must not send") end)
    assert_raise RuntimeError, ~r/secret/, fn -> Bridge.remove_member("g@g.us", "1@lid") end
  end
end
