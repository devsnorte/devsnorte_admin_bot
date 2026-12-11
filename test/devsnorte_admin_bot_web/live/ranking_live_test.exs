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
    message(ana, %{status: :ok, ranking_topic: :technology})
    message(outro, %{status: :ok, group_jid: "2@g.us"})
    send(view.pid, {:moderation, :changed})
    assert has_element?(view, ".standings-leader a[href='/members/#{ana.id}']", "Ana")
    assert has_element?(view, "#rank-member-#{ana.id} .standings-score strong", "3")
    refute has_element?(view, "#rank-member-#{outro.id}")
    form(view, "#ranking-group", group: "2@g.us") |> render_change()
    assert_patch(view, "/ranking?group=2%40g.us")
    assert has_element?(view, "#rank-member-#{outro.id} a", "Participante ##{outro.id}")
    refute has_element?(view, "#rank-member-#{ana.id}")
    message(outro, %{status: :ok, group_jid: "2@g.us"})
    send(view.pid, {:moderation, :changed})
    assert has_element?(view, "#rank-member-#{outro.id} .standings-score strong", "2")
    send(view.pid, :new_week)
    assert has_element?(view, "#ranking-group option[selected][value='2@g.us']")
  end

  test "gives tied leaders the same place and keeps scoring help available", %{conn: conn} do
    for name <- ["Ana", "Bia"], do: message(member(%{name: name}), %{status: :ok})

    {:ok, view, _} = live(conn, "/ranking")
    assert has_element?(view, ".standings-leader:nth-child(1) .standings-place", "1º")
    assert has_element?(view, ".standings-leader:nth-child(2) .standings-place", "1º")
    assert has_element?(view, "#ranking-rules summary", "Como os pontos são contados")
    assert has_element?(view, "#ranking-rules p", "sem limite diário")
  end
end
