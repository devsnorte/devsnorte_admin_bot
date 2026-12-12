defmodule DevsnorteAdminBot.RankingsTest do
  use DevsnorteAdminBot.DataCase, async: false
  import DevsnorteAdminBot.ModerationFixtures

  alias DevsnorteAdminBot.{Moderation, Rankings}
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
end
