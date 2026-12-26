defmodule DevsnorteAdminBot.RankingsTest do
  use DevsnorteAdminBot.DataCase, async: false
  import DevsnorteAdminBot.ModerationFixtures

  alias DevsnorteAdminBot.{Moderation, Privacy.Retention, Rankings}
  @group "120363@g.us"
  @now ~U[2026-12-02 12:00:00Z]

  test "counts every eligible message without a daily cap, by group and week in Belém" do
    ana = member()
    bob = member()

    for _ <- 1..12 do
      message(ana, %{status: :ok, sent_at: ~U[2026-12-01 02:59:59Z]})
    end

    for attrs <- [
          %{sent_at: ~U[2026-12-01 03:00:00Z]},
          %{sent_at: ~U[2026-11-30 02:59:59Z]},
          %{sent_at: ~U[2026-12-02 12:00:01Z]},
          %{sent_at: @now, group_jid: "2@g.us"}
        ] do
      message(ana, Map.put(attrs, :status, :ok))
    end

    message(bob, %{status: :skipped, sender_is_admin: true, sent_at: ~U[2026-11-30 03:00:00Z]})

    assert Enum.map(Rankings.top(@group, @now), &{&1.member_id, &1.score}) == [
             {ana.id, 13},
             {bob.id, 1}
           ]

    assert [%{score: 1}] = Rankings.top("2@g.us", @now)
    assert [%{score: 1}] = Rankings.top(@group, ~U[2026-11-30 02:59:59Z])
    assert [] = Rankings.top(@group, ~U[2026-12-07 03:00:00Z])
  end

  test "counts finalized contributions, respects edits, and reacts to review decisions" do
    m = member()

    for attrs <- [
          %{status: :ok, kind: :image, text: nil},
          %{status: :skipped, sender_is_admin: true},
          %{status: :ok, kind: :sticker, text: nil},
          %{status: :ok, text: "  "},
          %{status: :ok, awaiting_original: true},
          %{status: :skipped},
          %{status: :pending},
          %{status: :flagged},
          %{status: :error},
          %{status: :violation},
          %{status: :skipped, sender_is_admin: true, kind: :voice_note},
          %{status: :ok, kind: :sound_sticker}
        ],
        do: message(m, Map.put(attrs, :sent_at, @now))

    review = review_message(m, %{sent_at: @now})
    assert [%{score: 3}] = Rankings.top(@group, @now)
    assert :ok = Moderation.dismiss_review(review.id, "admin@test")
    assert [%{score: 4}] = Rankings.top(@group, @now)

    attrs = %{
      "id" => "edited",
      "sender_jid" => m.jid,
      "group_jid" => @group,
      "kind" => "text",
      "text" => "Olá",
      "sender_is_admin" => false,
      "sent_at" => DateTime.to_iso8601(@now)
    }

    assert {:ok, _} = Moderation.ingest(attrs)
    original = Repo.get!(DevsnorteAdminBot.Moderation.Message, "edited")
    Moderation.finish(original, :ok)
    assert {:ok, _} = Moderation.ingest(attrs)
    assert [%{score: 5}] = Rankings.top(@group, @now)

    assert {:ok, _} =
             Moderation.ingest(
               Map.merge(attrs, %{
                 "text" => "editada",
                 "edited" => true,
                 "edited_at" => "2026-12-02T12:01:00Z"
               })
             )

    assert [%{score: 4}] = Rankings.top(@group, @now)
  end

  test "ties share places with stable ordering at the ten-member cutoff" do
    [first | rest] =
      for _ <- 1..12 do
        m = member()
        message(m, %{status: :ok, sent_at: @now})
        m
      end

    message(first, %{status: :ok, sent_at: @now})

    [leader | tied] = Rankings.top(@group, @now)
    assert {leader.member_id, leader.score, leader.place} == {first.id, 2, 1}
    assert Enum.all?(tied, &(&1.place == 2 && &1.score == 1))
    assert Enum.map(tied, & &1.member_id) == Enum.map(Enum.take(rest, 9), & &1.id)
  end

  test "the all-time total adds up the weekly scores, each under its own weights" do
    topics = [:technology, :community, :off_topic, nil]
    members = for _ <- topics, do: member()
    before_change = ~U[2026-12-07 02:59:59Z]
    after_change = ~U[2026-12-07 03:00:00Z]
    now = ~U[2026-12-09 12:00:00Z]

    for {m, topic} <- Enum.zip(members, topics),
        sent_at <- [before_change, after_change] do
      message(m, %{status: :ok, ranking_topic: topic, sent_at: sent_at})
    end

    first = hd(members)
    message(first, %{status: :ok, group_jid: "2@g.us", sent_at: after_change})
    message(first, %{status: :ok, sent_at: DateTime.add(now, 1)})

    scores = fn rows -> Map.new(rows, &{&1.member_id, &1.score}) end
    by_topic = fn values -> members |> Enum.map(& &1.id) |> Enum.zip(values) |> Map.new() end

    assert scores.(Rankings.top(@group, before_change)) == by_topic.([2, 1, -1, 1])
    assert scores.(Rankings.top(@group, now)) == by_topic.([3, 1, -1, 0])
    assert scores.(Rankings.all_time(@group, now)) == by_topic.([5, 2, -2, 1])
  end

  test "points survive the content cleanup, while a blank unclassified text stays out" do
    original = Retention.enabled?()
    on_exit(fn -> Application.put_env(:devsnorte_admin_bot, :retention_enabled, original) end)
    Application.put_env(:devsnorte_admin_bot, :retention_enabled, true)
    m = member()

    old = %{
      status: :ok,
      sent_at: ~U[2026-12-08 12:00:00Z],
      updated_at: DateTime.add(DateTime.utc_now(:second), -8, :day)
    }

    classified = message(m, Map.put(old, :ranking_topic, :technology))
    message(m, Map.put(old, :text, "  "))

    assert :ok = perform_job(Retention, %{})
    assert Repo.reload!(classified).text == nil
    assert [%{score: 3}] = Rankings.all_time(@group, ~U[2026-12-09 12:00:00Z])
  end

  test "a member the bot removed leaves every ranking until posting in the group again" do
    [gone, second, third] = members = for _ <- 1..3, do: member()
    removed_at = ~U[2026-12-02 10:00:00Z]

    # Sent in the very second of the removal, so none of these counts as coming back.
    for {m, points} <- Enum.zip(members, [3, 2, 1]), _ <- 1..points do
      message(m, %{status: :ok, sent_at: removed_at})
    end

    rankings = fn ->
      [
        Rankings.top(@group, @now),
        Rankings.all_time(@group, @now),
        Rankings.yesterday_top_five(@group, ~D[2026-12-03])
      ]
      |> Enum.map(fn rows -> Enum.map(rows, &{&1.place, &1.member_id}) end)
      |> Enum.uniq()
    end

    everyone = [{1, gone.id}, {2, second.id}, {3, third.id}]
    assert rankings.() == [everyone]

    Repo.insert_all("memberships", [
      %{member_id: gone.id, group_jid: @group, removed_at: removed_at},
      %{member_id: second.id, group_jid: "2@g.us", removed_at: removed_at}
    ])

    assert rankings.() == [[{1, second.id}, {2, third.id}]]

    # Any new message shows an admin added them back, even one that earns no points.
    back = %{
      "id" => "back",
      "sender_jid" => gone.jid,
      "group_jid" => @group,
      "kind" => "voice_note",
      "sent_at" => DateTime.to_iso8601(@now)
    }

    assert {:ok, :new} = Moderation.ingest(back)
    assert rankings.() == [everyone]
  end

  test "members only see positive totals, without phone numbers in names" do
    rows =
      for {name, score, id} <- [
            {"Ana\n*Norte*", 3, 1},
            {"+55 (91) 98765-4321", 2, 2},
            {"ana@example.com", 1, 3},
            {"Zero", 0, 4},
            {"Negativo", -1, 5}
          ],
          do: %{name: name, score: score, member_id: id, place: id}

    assert Enum.map(Rankings.for_members(rows), & &1.name) ==
             ["Ana Norte", "Participante #2", "Participante #3"]
  end
end
