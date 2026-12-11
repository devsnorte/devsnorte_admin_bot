defmodule DevsnorteAdminBot.RankingTopicWorkerTest do
  use DevsnorteAdminBot.DataCase, async: true
  import DevsnorteAdminBot.ModerationFixtures
  alias DevsnorteAdminBot.{Moderation, Rankings, RankingTopicWorker}
  alias DevsnorteAdminBot.Moderation.{Action, Infringement, Message}

  @group "120363@g.us"
  @now ~U[2026-12-09 12:00:00Z]
  @job_id "TOPIC-1"

  defp args(m), do: %{"id" => m.id, "group" => m.group_jid, "revision" => m.revision}
  defp run(m), do: perform_job(RankingTopicWorker, args(m))

  defp stub(topic, probability) do
    Req.Test.stub(Jev.HTTP, fn conn ->
      Jev.Test.respond(conn,
        topic: topic,
        probabilities: %{topic: %{topic => probability, :unclear => 1 - probability}}
      )
    end)
  end

  test "a technical reply sends bounded earlier eligible text in chronological order, from this group only" do
    m = member()
    reply = message(m, %{text: "Funcionou nessa versão!", status: :ok, sent_at: @now})

    for n <- 1..7 do
      message(m, %{text: "Depuração #{n}", status: :ok, sent_at: DateTime.add(@now, -n, :minute)})
    end

    for attrs <- [
          %{group_jid: "other@g.us"},
          %{status: :violation},
          %{status: :pending},
          %{sent_at: @now},
          %{sent_at: DateTime.add(@now, 1, :second)},
          %{sent_at: DateTime.add(@now, -16, :minute)}
        ] do
      message(
        m,
        Map.merge(%{text: "omit", status: :ok, sent_at: DateTime.add(@now, -10, :second)}, attrs)
      )
    end

    Req.Test.stub(Jev.HTTP, fn conn ->
      {request, conn} = Jev.Test.request(conn)

      assert request["state"] == %{
               "message" => %{"text" => reply.text},
               "recent_messages" => Enum.map(6..1//-1, &"Depuração #{&1}")
             }

      Jev.Test.respond(conn,
        topic: :technology,
        probabilities: %{topic: %{technology: 0.96, unclear: 0.04}}
      )
    end)

    assert :ok = run(reply)
    assert Repo.reload!(reply).ranking_topic == :technology
    Req.Test.stub(Jev.HTTP, fn _ -> flunk("already scored") end)
    assert :ok = run(reply)
  end

  test "the conversation expires after fifteen minutes even when there are few replies" do
    m = member()

    for {offset, text} <- [{-901, "Antiga"}, {-900, "No limite"}, {-10, "Outra pergunta"}] do
      message(m, %{text: text, status: :ok, sent_at: DateTime.add(@now, offset, :second)})
    end

    reply = message(m, %{status: :ok, text: "Sim!", sent_at: @now})

    Req.Test.stub(Jev.HTTP, fn conn ->
      {request, conn} = Jev.Test.request(conn)
      assert request["state"]["recent_messages"] == ["No limite", "Outra pergunta"]
      Jev.Test.respond(conn, topic: :community)
    end)

    assert :ok = run(reply)
    assert Repo.reload!(reply).ranking_topic == :community
  end

  test "net scores are shared by both rankings and only positive daily totals are announced" do
    ana = member()
    bob = member()

    for {m, topic, confidence} <- [
          {ana, :technology, 0.96},
          {ana, :community, 0.94},
          {ana, :off_topic, 0.96},
          {bob, :off_topic, 0.96}
        ] do
      post = message(m, %{status: :ok, sent_at: @now})
      stub(topic, confidence)
      assert :ok = run(post)
    end

    assert Enum.map(Rankings.top(@group, @now), &{&1.member_id, &1.score}) == [
             {ana.id, 2},
             {bob.id, -1}
           ]

    assert [%{score: 2}] = Rankings.yesterday_top_five(@group, ~D[2026-12-10])
    assert Repo.aggregate(Infringement, :count) == 0
    assert Repo.aggregate(Action, :count) == 0
  end

  test "uncertain, incomplete, or unavailable classifications never deduct points" do
    m = member()

    for {text, confidence} <- [{"Bom dia!", 0.61}, {String.duplicate("a", 2500), 0.99}] do
      post = message(m, %{text: text, status: :ok, sent_at: @now})
      stub(:off_topic, confidence)
      assert :ok = run(post)
      assert Repo.reload!(post).ranking_topic == :unclear
    end

    post = message(m, %{status: :ok, sent_at: @now})
    Req.Test.stub(Jev.HTTP, &Jev.Test.error(&1, 503, "unavailable"))
    assert {:error, _} = run(post)
    assert Repo.reload!(post).ranking_topic == nil
    assert [%{score: 3}] = Rankings.top(@group, @now)
  end

  test "edits invalidate a score, ignore stale results and score the new revision once" do
    attrs = %{
      "id" => @job_id,
      "sender_jid" => "700@lid",
      "group_jid" => @group,
      "kind" => "text",
      "text" => "Futebol",
      "sender_is_admin" => false,
      "sent_at" => DateTime.to_iso8601(@now)
    }

    assert {:ok, :new} = Moderation.ingest(attrs)
    original = Repo.get!(Message, @job_id)
    assert {:ok, _} = Moderation.finish(original, :ok)
    assert_enqueued(worker: RankingTopicWorker, args: args(original))
    stub(:off_topic, 0.95)
    assert :ok = run(original)
    assert [%{score: -1}] = Rankings.top(@group, @now)

    assert {:ok, :edited} =
             Moderation.ingest(
               Map.merge(attrs, %{
                 "edited" => true,
                 "text" => "Elixir",
                 "edited_at" => "2026-12-09T12:02:00Z"
               })
             )

    edited = Repo.reload!(original)
    assert edited.ranking_topic == nil
    assert {:ok, _} = Moderation.finish(edited, :ok)
    assert_enqueued(worker: RankingTopicWorker, args: args(edited))
    assert :ok = run(original)
    assert Repo.reload!(edited).ranking_topic == nil
    stub(:technology, 0.96)
    assert :ok = run(edited)
    assert [%{score: 2}] = Rankings.top(@group, @now)
  end

  test "an edit during a classification request cannot apply the old deduction" do
    m = member()
    post = message(m, %{status: :ok, sent_at: @now})

    Req.Test.stub(Jev.HTTP, fn conn ->
      edit = %{
        "id" => post.id,
        "sender_jid" => m.jid,
        "group_jid" => @group,
        "kind" => "text",
        "text" => "Uma pergunta sobre Phoenix",
        "sender_is_admin" => false,
        "edited" => true,
        "sent_at" => "2026-12-09T12:01:00Z"
      }

      assert {:ok, :edited} = Moderation.ingest(edit)
      assert {:ok, _} = Moderation.finish(Repo.reload!(post), :ok)
      Jev.Test.respond(conn, topic: :off_topic)
    end)

    assert :ok = run(post)
    assert %{revision: 1, ranking_topic: nil, status: :ok} = Repo.reload!(post)
  end

  test "scores accepted verdicts, dismissed reviews and exempt admins, leaving exclusions and legacy points intact" do
    m = member()
    review = review_message(m)
    assert :ok = Moderation.dismiss_review(review.id, "admin@test")
    assert_enqueued(worker: RankingTopicWorker, args: args(review))

    admin = message(m, %{sender_is_admin: true})
    assert {:ok, _} = Moderation.finish(admin, :skipped)
    assert_enqueued(worker: RankingTopicWorker, args: args(admin))

    approved = message(m)
    assert {:ok, :none} = Moderation.apply_verdict(approved, nil, %{"violation" => false}, "bot")
    assert_enqueued(worker: RankingTopicWorker, args: args(approved))

    for attrs <- [
          %{kind: :voice_note},
          %{kind: :sticker, text: nil},
          %{group_jid: "else@g.us"},
          %{awaiting_original: true},
          %{ranking_topic: :legacy}
        ] do
      post = message(m, attrs)
      assert {:ok, _} = Moderation.finish(post, :ok)
      refute_enqueued(worker: RankingTopicWorker, args: args(post))
    end
  end
end
