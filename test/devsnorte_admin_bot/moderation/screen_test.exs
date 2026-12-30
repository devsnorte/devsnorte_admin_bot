defmodule DevsnorteAdminBot.Moderation.ScreenTest do
  use ExUnit.Case, async: true
  alias DevsnorteAdminBot.Moderation.Screen

  @low [bet: 0.01, piracy: 0.02, political: 0.01, conduct: 0.0, sales: 0.0]

  defp screened(reply) do
    Req.Test.stub(Jev.HTTP, &Jev.Test.respond(&1, reply))
    {:ok, r} = Screen.screen("oi pessoal")
    r
  end

  test "all low and :ok is not flagged" do
    refute Screen.flagged?(screened([category: :ok] ++ @low))
  end

  test "ok category with a noul above the threshold is flagged" do
    assert Screen.flagged?(screened([category: :ok] ++ Keyword.put(@low, :political, 0.35)))
  end

  test "non-ok category is flagged even when all nouls are low" do
    assert Screen.flagged?(screened([category: :bet] ++ @low))
  end

  test "a noul exactly at the threshold is flagged" do
    assert Screen.flagged?(screened([category: :ok] ++ Keyword.put(@low, :bet, 0.2)))
  end

  test "a sales noul above the threshold is flagged" do
    assert Screen.flagged?(screened([category: :ok] ++ Keyword.put(@low, :sales, 0.5)))
    assert Screen.flagged?(screened([category: :sales] ++ @low))
  end

  test "a missing noul key is maximally suspicious instead of raising" do
    reply = %{category: :ok, bet: 0.0, piracy: 0.0, political: 0.0}
    assert Screen.flagged?(reply, 0.2)
    refute Screen.supports?(reply, "conduct")
    assert Screen.supports?(Map.put(reply, :conduct, 0.9), "conduct")
    assert Screen.supports?(%{reply | category: :conduct}, "conduct")
  end

  test "Jev 500 returns an error" do
    Req.Test.stub(Jev.HTTP, &Jev.Test.error(&1, 500, "boom"))
    assert {:error, _} = Screen.screen("oi")
  end

  test "sends the text as message.text in state" do
    test_pid = self()

    Req.Test.stub(Jev.HTTP, fn conn ->
      {request, conn} = Jev.Test.request(conn)
      send(test_pid, {:state, request["state"]})
      Jev.Test.respond(conn, [category: :ok] ++ @low)
    end)

    assert {:ok, _} = Screen.screen("aposte agora")
    assert_receive {:state, %{"message" => %{"text" => "aposte agora"}}}
  end
end
