defmodule DevsnorteAdminBot.ModerationTest do
  use DevsnorteAdminBot.DataCase, async: false

  alias DevsnorteAdminBot.Identity.Membership
  alias DevsnorteAdminBot.Moderation
  alias DevsnorteAdminBot.Moderation.{Infringement, Member, Message, ModerateWorker}
  alias DevsnorteAdminBot.Repo

  import Ecto.Query, only: [from: 2]

  defp attrs(overrides \\ %{}) do
    Map.merge(
      %{
        "id" => "3EB0A1",
        "group_jid" => "120363@g.us",
        "sender_jid" => "123456@lid",
        "sender_phone" => "5591999999999",
        "sender_name" => "Fulano",
        "sender_is_admin" => false,
        "kind" => "text",
        "text" => "bom dia",
        "sent_at" => "2026-11-03T12:00:00Z",
        "edited" => false
      },
      overrides
    )
  end

  test "new message creates member and message and enqueues a job" do
    assert {:ok, :new} = Moderation.ingest(attrs())
    assert [%Message{id: "3EB0A1", status: :pending}] = Repo.all(Message)
    assert [%Member{jid: "123456@lid"}] = Repo.all(Member)
    assert_enqueued(worker: ModerateWorker, args: %{message_id: "3EB0A1"})
  end

  test "duplicate message is reported and enqueues nothing more" do
    assert {:ok, :new} = Moderation.ingest(attrs())
    assert {:ok, :duplicate} = Moderation.ingest(attrs())
    assert Repo.aggregate(Message, :count) == 1
    assert [_one] = all_enqueued(worker: ModerateWorker)
  end

  test "a null sender_phone keeps the stored phone; a new phone replaces it" do
    assert {:ok, :new} = Moderation.ingest(attrs())

    assert {:ok, :new} =
             Moderation.ingest(attrs(%{"id" => "3EB0A2", "sender_phone" => nil}))

    assert [%Member{phone: "5591999999999"}] = Repo.all(Member)

    assert {:ok, :new} =
             Moderation.ingest(attrs(%{"id" => "3EB0A3", "sender_phone" => "5591888888888"}))

    assert [%Member{phone: "5591888888888"}] = Repo.all(Member)
  end

  test "second message from the same sender updates the name, keeps one member" do
    assert {:ok, :new} = Moderation.ingest(attrs())

    assert {:ok, :new} =
             Moderation.ingest(attrs(%{"id" => "3EB0A2", "sender_name" => "Fulano Novo"}))

    assert [%Member{name: "Fulano Novo"}] = Repo.all(Member)
  end

  test "upsert never resurrects a removed member" do
    assert {:ok, :new} = Moderation.ingest(attrs())
    Member |> Repo.one!() |> Ecto.Changeset.change(status: :removed) |> Repo.update!()
    assert {:ok, :new} = Moderation.ingest(attrs(%{"id" => "3EB0A2"}))
    assert [%Member{status: :removed}] = Repo.all(Member)
  end

  test "a message sent to the group after the removal brings the member back" do
    group = attrs()["group_jid"]
    assert {:ok, :new} = Moderation.ingest(attrs())
    member = Repo.one!(Member)
    now = DateTime.utc_now(:second)
    assert {:ok, :removed} = Membership.remove(%{member_id: member.id, group_jid: group})
    Repo.update!(Ecto.Changeset.change(member, status: :removed, removed_at: now))

    post = fn id, seconds, overrides ->
      sent_at = now |> DateTime.add(seconds) |> DateTime.to_iso8601()
      attrs(Map.merge(%{"id" => id, "sent_at" => sent_at}, overrides)) |> Moderation.ingest()
    end

    # Delivered late, or sent to another group: neither says anything about this removal.
    assert {:ok, :new} = post.("LATE", -60, %{})
    assert {:error, :already_removed} = Moderation.ban_member(member.id, "admin@x")
    assert {:ok, :new} = post.("ELSEWHERE", 60, %{"group_jid" => "2@g.us"})
    assert Repo.reload!(member).status == :removed
    assert Membership.removed?(member.id, group)

    assert {:ok, :new} = post.("BACK", 120, %{})
    assert %Member{status: :active, removed_at: nil} = Repo.reload!(member)
    assert {:ok, %{group_jid: ^group}} = Moderation.ban_member(member.id, "admin@x")
  end

  test "invalid payload returns a changeset and persists nothing" do
    assert {:error, %Ecto.Changeset{}} = Moderation.ingest(Map.delete(attrs(), "kind"))
    assert Repo.aggregate(Member, :count) == 0
    assert Repo.aggregate(Message, :count) == 0
  end

  describe "media" do
    alias DevsnorteAdminBot.Moderation.MessageMedia

    defp item(data, mime \\ "image/jpeg"), do: %{"mime" => mime, "data" => Base.encode64(data)}

    defp stored,
      do:
        Repo.all(from(mm in MessageMedia, order_by: mm.position, select: {mm.position, mm.mime}))

    test "ingest stores every item in order" do
      assert {:ok, :new} =
               Moderation.ingest(attrs(%{"kind" => "image", "media" => [item("a"), item("b")]}))

      assert stored() == [{0, "image/jpeg"}, {1, "image/jpeg"}]
      assert [%{data: "a"}, %{data: "b"}] = Moderation.list_media("3EB0A1")
    end

    test "invalid media rejects the whole delivery" do
      for bad <- [
            [%{"mime" => "image/jpeg", "data" => "not base64!!"}],
            [item("a", "image/heic")],
            [item("a"), item("b"), item("c"), item("d")],
            [item("")],
            [],
            "x",
            [%{"mime" => "image/jpeg"}]
          ] do
        assert {:error, %Ecto.Changeset{}} = Moderation.ingest(attrs(%{"media" => bad})),
               inspect(bad)
      end

      assert Repo.aggregate(Message, :count) == 0
      assert Repo.aggregate(MessageMedia, :count) == 0
    end

    test "an item over 5 MiB is rejected" do
      big = item(:binary.copy("a", 5 * 1024 * 1024 + 1))
      assert {:error, %Ecto.Changeset{}} = Moderation.ingest(attrs(%{"media" => [big]}))
    end

    test "an edit and a redelivery without media keep the stored media" do
      assert {:ok, :new} = Moderation.ingest(attrs(%{"kind" => "image", "media" => [item("a")]}))
      assert {:ok, :duplicate} = Moderation.ingest(attrs(%{"kind" => "image"}))

      assert {:ok, :edited} =
               Moderation.ingest(
                 attrs(%{"kind" => "image", "text" => "legenda", "edited" => true})
               )

      assert {:ok, :edited} =
               Moderation.ingest(
                 attrs(%{"edited" => true, "media" => nil, "sent_at" => "2026-11-03T12:01:00Z"})
               )

      assert [%{data: "a"}] = Moderation.list_media("3EB0A1")
    end

    test "a late original restores images once and preserves the newest edit" do
      edit =
        attrs(%{
          "kind" => "image",
          "edited" => true,
          "text" => "newest",
          "edited_at" => "2026-11-03T12:05:00.500Z",
          "sent_at" => "2026-11-03T12:05:00Z"
        })

      assert {:ok, :new} = Moderation.ingest(edit)
      old = Repo.get!(Message, "3EB0A1")

      assert {:ok, :duplicate} =
               Moderation.ingest(
                 Map.merge(edit, %{"text" => "older", "edited_at" => "2026-11-03T12:05:00.100Z"})
               )

      original = attrs(%{"kind" => "image", "media" => [item("photo")]})
      assert {:ok, :edited} = Moderation.ingest(original)
      assert {:ok, :duplicate} = Moderation.ingest(original)
      assert {:ok, :duplicate} = Moderation.ingest(edit)
      assert [%{data: "photo"}] = Moderation.list_media(old.id)

      assert %{text: "newest", sent_at: ~U[2026-11-03 12:00:00Z], awaiting_original: false} =
               Repo.reload!(old)

      assert {:ok, :stale} = Moderation.finish(old, :skipped)
      assert [_, _] = all_enqueued(worker: ModerateWorker)
    end

    test "an edit never replaces the stored media" do
      assert {:ok, :new} = Moderation.ingest(attrs(%{"media" => [item("a")]}))

      assert {:ok, :edited} =
               Moderation.ingest(attrs(%{"edited" => true, "media" => [item("zzz")]}))

      assert [%{data: "a"}] = Moderation.list_media("3EB0A1")
    end
  end

  describe "edits" do
    defp edit(overrides \\ %{}) do
      attrs(Map.merge(%{"edited" => true, "sent_at" => "2026-11-03T12:05:00Z"}, overrides))
    end

    defp set_status(id, status, extra \\ []) do
      Message
      |> Repo.get!(id)
      |> Ecto.Changeset.change([status: status] ++ extra)
      |> Repo.update!()
    end

    test "edit of an unknown id is ingested as a new message" do
      assert {:ok, :new} = Moderation.ingest(edit())
      assert [%Message{id: "3EB0A1", status: :pending}] = Repo.all(Message)
      assert_enqueued(worker: ModerateWorker, args: %{message_id: "3EB0A1"})
    end

    test "edit of a classified message resets it and enqueues a new job" do
      assert {:ok, :new} = Moderation.ingest(attrs())
      set_status("3EB0A1", :ok, screen: %{"category" => "ok"}, verdict: %{"x" => 1})

      assert {:ok, :edited} =
               Moderation.ingest(edit(%{"text" => "aposte no tigrinho", "kind" => "image"}))

      m = Repo.get!(Message, "3EB0A1")
      assert m.status == :pending
      assert m.text == "aposte no tigrinho"
      assert m.kind == :image
      assert m.screen == nil and m.verdict == nil
      assert m.sent_at == ~U[2026-11-03 12:00:00Z]
      assert [_, _] = all_enqueued(worker: ModerateWorker)
    end

    test "edit updates sender_is_admin, including to unknown" do
      assert {:ok, :new} = Moderation.ingest(attrs())
      assert {:ok, :edited} = Moderation.ingest(edit(%{"sender_is_admin" => nil}))
      assert Repo.get!(Message, "3EB0A1").sender_is_admin == nil
    end

    test "edit of a violation only updates the text; no job, no second infringement" do
      assert {:ok, :new} = Moderation.ingest(attrs())
      m = set_status("3EB0A1", :violation)

      Repo.insert!(%Infringement{
        member_id: m.member_id,
        message_id: m.id,
        category: :bet,
        reason: "x",
        created_by: "bot"
      })

      assert {:ok, :edit_ignored} = Moderation.ingest(edit(%{"text" => "outro texto"}))
      m = Repo.get!(Message, "3EB0A1")
      assert m.status == :violation
      assert m.text == "outro texto"
      assert [_one] = all_enqueued(worker: ModerateWorker)
      assert Repo.aggregate(Infringement, :count) == 1
    end

    test "non-edit redelivery of an existing id is still a duplicate" do
      assert {:ok, :new} = Moderation.ingest(attrs())
      assert {:ok, :duplicate} = Moderation.ingest(attrs(%{"text" => "changed"}))
      assert Repo.get!(Message, "3EB0A1").text == "bom dia"
      assert [_one] = all_enqueued(worker: ModerateWorker)
    end

    test "invalid edit returns a changeset and changes nothing" do
      assert {:ok, :new} = Moderation.ingest(attrs())
      assert {:error, %Ecto.Changeset{}} = Moderation.ingest(edit(%{"kind" => nil}))
      assert Repo.get!(Message, "3EB0A1").kind == :text
    end
  end
end
