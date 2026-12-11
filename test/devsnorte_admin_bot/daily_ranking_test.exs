defmodule DevsnorteAdminBot.DailyRankingTest do
  use DevsnorteAdminBot.DataCase, async: false
  import DevsnorteAdminBot.ModerationFixtures

  alias DevsnorteAdminBot.{Bridge, DailyRanking, RankingPost}

  @morning ~U[2026-12-11 11:00:00Z]
  @yesterday ~U[2026-12-10 03:00:00Z]

  test "publishes yesterday's top five once, with scores and safe names, to the configured group" do
    names = ["Ana\n*Norte*", "5591987654321", nil, "Bia", "Iara", "Lia"]

    members =
      for {name, n} <- Enum.with_index(names) do
        m = member(%{name: name})

        for _ <- 1..(6 - n),
            do: message(m, %{ranking_topic: :community, status: :ok, sent_at: @yesterday})

        m
      end

    outsider = member(%{name: "Outro grupo"})

    for _ <- 1..10,
        do: message(outsider, %{status: :ok, group_jid: "9@g.us", sent_at: @yesterday})

    # Belém midnight is 03:00 UTC, so only the first of these counts for yesterday.
    message(hd(members), %{
      ranking_topic: :community,
      status: :ok,
      sent_at: ~U[2026-12-11 02:59:59Z]
    })

    message(hd(members), %{
      ranking_topic: :community,
      status: :ok,
      sent_at: ~U[2026-12-11 03:00:00Z]
    })

    message(hd(members), %{status: :violation, sent_at: @yesterday})

    message(hd(members), %{
      ranking_topic: :community,
      status: :ok,
      sent_at: ~U[2026-12-10 02:59:59Z]
    })

    test_pid = self()

    Req.Test.stub(Bridge, fn conn ->
      assert conn.request_path == "/actions/ranking"
      assert [_] = Plug.Conn.get_req_header(conn, "x-bridge-signature")
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test_pid, {:post, Jason.decode!(body)})
      Req.Test.json(conn, %{"ok" => true})
    end)

    assert :ok = DailyRanking.publish(@morning, @morning)

    assert_receive {:post,
                    %{"group_jid" => "120363@g.us", "date" => "2026-12-11", "text" => text}}

    assert text =~ "10/12"
    assert text =~ "1º · Ana Norte — 7 pontos"
    assert text =~ "5º · Iara — 2 pontos"
    assert text =~ "Participante ##{Enum.at(members, 1).id}"
    refute text =~ "5591987654321"
    refute text =~ "Lia"
    refute text =~ "Outro grupo"
    assert :ok = DailyRanking.publish(@morning, DateTime.add(@morning, 5, :minute))
    refute_received {:post, _}
    assert Repo.one!(RankingPost).sent_at == @morning
  end

  test "a failed send retains the snapshot and the same delivery identity for a retry" do
    m = member(%{name: "Ana"})
    message(m, %{ranking_topic: :community, status: :ok, sent_at: @yesterday})
    Req.Test.stub(Bridge, &Plug.Conn.send_resp(&1, 502, "down"))
    assert {:error, _} = DailyRanking.publish(@morning, @morning)
    post = Repo.one!(RankingPost)
    assert post.sent_at == nil
    message(m, %{ranking_topic: :community, status: :ok, sent_at: @yesterday})

    Req.Test.stub(Bridge, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      assert Jason.decode!(body) == %{
               "group_jid" => post.group_jid,
               "text" => post.text,
               "date" => "2026-12-11"
             }

      assert post.text =~ "1 ponto"
      Req.Test.json(conn, %{"ok" => true})
    end)

    assert :ok = DailyRanking.publish(@morning, DateTime.add(@morning, 1, :hour))
    assert Repo.aggregate(RankingPost, :count) == 1
  end

  test "empty days and jobs outside this morning send nothing" do
    Req.Test.stub(Bridge, fn _conn -> flunk("unexpected ranking") end)
    assert :ok = DailyRanking.publish(@morning, @morning)
    message(member(), %{ranking_topic: :community, status: :ok, sent_at: @yesterday})

    for now <- [~U[2026-12-11 09:59:59Z], ~U[2026-12-11 15:00:00Z], ~U[2026-12-12 11:00:00Z]] do
      assert :ok = DailyRanking.publish(@morning, now)
    end

    assert Repo.aggregate(RankingPost, :count) == 0
  end
end
