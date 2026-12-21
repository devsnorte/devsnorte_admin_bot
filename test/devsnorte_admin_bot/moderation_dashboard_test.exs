defmodule DevsnorteAdminBot.ModerationDashboardTest do
  use DevsnorteAdminBot.DataCase, async: false

  import DevsnorteAdminBot.ModerationFixtures

  alias DevsnorteAdminBot.Moderation
  alias DevsnorteAdminBot.Moderation.{Action, ActionWorker, Infringement, Message}

  @old DateTime.add(DateTime.utc_now(:second), -200, :day)

  describe "list_members/0" do
    test "counts active and total strikes, orders by active, total, name" do
      zed = member(%{name: "Zed"})
      ana = member(%{name: "Ana"})
      bob = member(%{name: "Bob"})
      member(%{name: "Abel"})

      infringement(zed)
      infringement(zed, %{voided_at: DateTime.utc_now(:second), voided_by: "x"})
      infringement(zed, %{inserted_at: @old, updated_at: @old})
      infringement(ana)
      infringement(bob)
      infringement(bob)

      assert [
               %{name: "Bob", active_strikes: 2, total_strikes: 2},
               %{name: "Zed", active_strikes: 1, total_strikes: 2},
               %{name: "Ana", active_strikes: 1, total_strikes: 1},
               %{name: "Abel", active_strikes: 0, total_strikes: 0}
             ] = Moderation.list_members()
    end
  end

  describe "media" do
    test "dashboard queries preload mime and position, never the blob" do
      m = member()
      msg = m |> review_message() |> media([{"image/jpeg", "a"}, {"image/jpeg", "b"}])

      assert [%{media: [first, second]}] = Moderation.list_review()
      assert {first.position, second.position} == {0, 1}
      assert first.mime == "image/jpeg"
      assert is_nil(first.data)

      assert %{messages: [%{media: [%{data: nil}, %{data: nil}]}]} = Moderation.get_member!(m.id)
      assert msg.id
    end

    test "get_media/2 and list_media/1 return the blobs in order" do
      msg = member() |> message() |> media([{"image/jpeg", "a"}, {"image/png", "b"}])

      assert {"image/png", "b"} = Moderation.get_media(msg.id, 1)
      assert is_nil(Moderation.get_media(msg.id, 2))

      assert [%{mime: "image/jpeg", data: "a"}, %{mime: "image/png", data: "b"}] =
               Moderation.list_media(msg.id)
    end
  end

  describe "get_member!/1" do
    test "returns infringements, messages and actions newest first, messages capped at 50" do
      m = member()
      first = infringement(m, %{inserted_at: @old, updated_at: @old})
      second = infringement(m)
      action(m)
      for _ <- 1..55, do: message(m)

      loaded = Moderation.get_member!(m.id)
      assert Enum.map(loaded.infringements, & &1.id) == [second.id, first.id]
      assert length(loaded.messages) == 50
      assert [%Action{}] = loaded.actions
    end
  end

  test "list_review/0 returns only review messages with member, newest first" do
    m = member()
    old = review_message(m, %{sent_at: @old})
    new = review_message(m)
    message(m)

    assert [%{id: id1, member: %{}}, %{id: id2}] = Moderation.list_review()
    assert [id1, id2] == [new.id, old.id]
    assert Moderation.review_count() == 2
  end

  test "list_actions/1 is newest first, limited, with member" do
    m = member()
    a1 = action(m)
    a2 = action(m)

    assert [%{id: id, member: %{}}] = Moderation.list_actions(1)
    assert id == a2.id
    assert [_, %{id: id1}] = Moderation.list_actions()
    assert id1 == a1.id
  end

  describe "void_infringement/2" do
    test "voids, records who, and broadcasts" do
      i = infringement(member())
      Moderation.subscribe()

      assert :ok = Moderation.void_infringement(i.id, "admin@x")
      assert_receive {:moderation, :changed}
      assert %{voided_at: %DateTime{}, voided_by: "admin@x"} = Repo.get!(Infringement, i.id)
    end

    test "refuses a second void and an unknown id" do
      i = infringement(member())
      assert :ok = Moderation.void_infringement(i.id, "a")
      assert {:error, :already_voided} = Moderation.void_infringement(i.id, "b")
      assert %{voided_by: "a"} = Repo.get!(Infringement, i.id)
      assert {:error, :not_found} = Moderation.void_infringement(0, "a")
    end
  end

  describe "ban_member/2" do
    test "inserts a pending remove action for the latest message's group and enqueues it" do
      m = member()
      message(m, %{group_jid: "old@g.us", sent_at: @old})
      message(m, %{group_jid: "new@g.us"})

      assert {:ok, %Action{} = action} = Moderation.ban_member(m.id, "admin@x")

      assert %{
               kind: :remove_member,
               status: :pending,
               group_jid: "new@g.us",
               created_by: "admin@x"
             } = action

      assert_enqueued(worker: ActionWorker, args: %{action_id: action.id})
    end

    test "refuses removed members, pending bans, and members without messages" do
      removed = member(%{status: :removed})
      message(removed)
      assert {:error, :already_removed} = Moderation.ban_member(removed.id, "a")

      pending = member()
      message(pending)
      action(pending)
      assert {:error, :ban_pending} = Moderation.ban_member(pending.id, "a")

      silent = member()
      assert {:error, :no_messages} = Moderation.ban_member(silent.id, "a")
      assert {:error, :not_found} = Moderation.ban_member(0, "a")
      refute_enqueued(worker: ActionWorker)
    end

    test "a failed earlier ban does not block a new one" do
      m = member()
      message(m)
      action(m, %{status: :failed})
      assert {:ok, _} = Moderation.ban_member(m.id, "a")
    end
  end

  describe "confirm_review/2" do
    test "punishes even though the admin status is unknown, with the admin as actor" do
      m = member()
      msg = review_message(m)

      assert {:ok, :strike} = Moderation.confirm_review(msg.id, "admin@x")

      assert %{status: :violation, verdict: verdict} = Repo.get!(Message, msg.id)
      refute Map.has_key?(verdict, "review_reason")
      assert verdict["confidence"] == "high"
      assert verdict["confirmed_by"] == "admin@x"

      assert [%{category: :piracy, created_by: "admin@x", message_id: id}] =
               Repo.all(Infringement)

      assert id == msg.id
      assert [%{kind: :delete_message, created_by: "admin@x"}] = Repo.all(Action)
      assert_enqueued(worker: ActionWorker)
    end

    test "a sales review is confirmed into a strike, not sent back to review" do
      verdict = %{
        "violation" => true,
        "category" => "sales",
        "confidence" => "medium",
        "reason_pt" => "Vende curso"
      }

      msg = review_message(member(), %{verdict: verdict, sender_is_admin: false})

      assert {:ok, :strike} = Moderation.confirm_review(msg.id, "admin@x")
      assert %{status: :violation} = Repo.get!(Message, msg.id)

      assert [%{category: :sales, created_by: "admin@x", message_id: id}] =
               Repo.all(Infringement)

      assert id == msg.id
      assert [%{kind: :delete_message}] = Repo.all(Action)
    end

    test "human confirmation preserves the original score" do
      m = member()

      verdict = %{
        "violation" => true,
        "category" => "bet",
        "confidence" => 72,
        "reason_pt" => "x"
      }

      msg = review_message(m, %{verdict: verdict, sender_is_admin: false})

      assert {:ok, :ban} = Moderation.confirm_review(msg.id, "admin@x")
      assert Repo.reload!(msg).verdict["confidence"] == 72

      assert Repo.all(Action) |> Enum.map(& &1.kind) |> Enum.sort() ==
               [:delete_message, :remove_member]
    end

    test "category none cannot be confirmed" do
      m = member()
      verdict = %{"violation" => true, "category" => "none", "confidence" => "low"}
      msg = review_message(m, %{verdict: verdict})

      assert {:error, :no_category} = Moderation.confirm_review(msg.id, "a")
      assert %{status: :review} = Repo.get!(Message, msg.id)
      assert Repo.all(Infringement) == []
    end

    test "refuses messages not in review and unknown ids" do
      msg = message(member(), %{status: :ok})
      assert {:error, :not_in_review} = Moderation.confirm_review(msg.id, "a")
      assert {:error, :not_found} = Moderation.confirm_review("nope", "a")
    end

    test "the second confirmation is refused, no double strike" do
      msg = review_message(member())
      assert {:ok, _} = Moderation.confirm_review(msg.id, "a")
      assert {:error, :not_in_review} = Moderation.confirm_review(msg.id, "a")
      assert [_one] = Repo.all(Infringement)
    end
  end

  describe "dismiss_review/2" do
    test "sets ok and records who dismissed" do
      Moderation.subscribe()
      msg = review_message(member())

      assert :ok = Moderation.dismiss_review(msg.id, "admin@x")
      assert_receive {:moderation, :changed}
      assert %{status: :ok, verdict: %{"dismissed_by" => "admin@x"}} = Repo.get!(Message, msg.id)
      assert Repo.all(Infringement) == []
    end

    test "refuses non-review messages" do
      msg = message(member(), %{status: :ok})
      assert {:error, :not_in_review} = Moderation.dismiss_review(msg.id, "a")
      assert {:error, :not_found} = Moderation.dismiss_review("nope", "a")
    end
  end

  describe "retry_action/2" do
    test "requeues a failed action" do
      a = action(member(), %{status: :failed, error: "boom"})

      assert :ok = Moderation.retry_action(a.id, "admin@x")
      assert %{status: :pending, error: nil} = Repo.get!(Action, a.id)
      assert_enqueued(worker: ActionWorker, args: %{action_id: a.id})
    end

    test "refuses actions that are not failed and enqueues nothing" do
      a = action(member(), %{status: :done})
      assert {:error, :not_failed} = Moderation.retry_action(a.id, "a")
      refute_enqueued(worker: ActionWorker)
    end
  end
end
