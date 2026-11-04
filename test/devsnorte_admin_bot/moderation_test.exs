defmodule DevsnorteAdminBot.ModerationTest do
  use DevsnorteAdminBot.DataCase, async: false

  alias DevsnorteAdminBot.Moderation
  alias DevsnorteAdminBot.Moderation.{Member, Message, ModerateWorker}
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
        "sent_at" => "2026-11-03T12:00:00Z"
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
end
