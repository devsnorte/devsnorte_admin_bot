defmodule DevsnorteAdminBot.ModerationTest do
  use DevsnorteAdminBot.DataCase, async: false

  alias DevsnorteAdminBot.Moderation
  alias DevsnorteAdminBot.Moderation.{Infringement, Member, Message, ModerateWorker}
  alias DevsnorteAdminBot.Repo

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

  test "invalid payload returns a changeset and persists nothing" do
    assert {:error, %Ecto.Changeset{}} = Moderation.ingest(Map.delete(attrs(), "kind"))
    assert Repo.aggregate(Member, :count) == 0
    assert Repo.aggregate(Message, :count) == 0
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
