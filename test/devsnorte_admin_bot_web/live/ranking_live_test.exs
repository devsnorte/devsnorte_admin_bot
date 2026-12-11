defmodule DevsnorteAdminBotWeb.RankingLiveTest do
  use DevsnorteAdminBotWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import DevsnorteAdminBot.ModerationFixtures
  alias DevsnorteAdminBot.Bridge

  setup {Req.Test, :set_req_test_from_context}

  setup do
    Req.Test.stub(Bridge, &Req.Test.json(&1, %{"logged_in" => true}))
    :ok
  end

  test "navigates between group rankings and updates the selected group live", %{conn: conn} do
    {:ok, view, _} = live(conn, "/ranking")
    assert has_element?(view, "nav a[aria-current=page]", "Ranking")
    assert has_element?(view, ".empty", "Ninguém pontuou")
    ana = member(%{name: "Ana"})
    outro = member(%{name: nil})
    message(ana, %{status: :ok})
    message(outro, %{status: :ok, group_jid: "2@g.us"})
    send(view.pid, {:moderation, :changed})
    assert has_element?(view, "#rank-member-#{ana.id} td:last-child", "1")
    refute has_element?(view, "#rank-member-#{outro.id}")
    form(view, "#ranking-group", group: "2@g.us") |> render_change()
    assert_patch(view, "/ranking?group=2%40g.us")
    assert has_element?(view, "#rank-member-#{outro.id} a", "Participante ##{outro.id}")
    refute has_element?(view, "#rank-member-#{ana.id}")
    message(outro, %{status: :ok, group_jid: "2@g.us"})
    send(view.pid, {:moderation, :changed})
    assert has_element?(view, "#rank-member-#{outro.id} td:last-child", "2")
    send(view.pid, :new_week)
    assert has_element?(view, "#ranking-group option[selected][value='2@g.us']")
  end
end
