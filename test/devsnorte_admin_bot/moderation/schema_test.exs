defmodule DevsnorteAdminBot.Moderation.SchemaTest do
  use DevsnorteAdminBot.DataCase, async: true

  alias DevsnorteAdminBot.Moderation.{Action, Infringement, Member, Message}

  defp insert_member(attrs \\ %{}) do
    %Member{}
    |> Member.changeset(Map.merge(%{jid: "123@lid", name: "Ana"}, attrs))
    |> Repo.insert()
  end

  test "inserts one of each record and reads them back with preloads" do
    {:ok, member} = insert_member()

    {:ok, message} =
      %Message{}
      |> Message.ingest_changeset(%{
        id: "MSG1",
        group_jid: "g@g.us",
        member_id: member.id,
        kind: :text,
        text: "hello",
        sent_at: ~U[2026-11-04 12:00:00Z]
      })
      |> Repo.insert()

    {:ok, _} =
      Repo.insert(%Infringement{
        member_id: member.id,
        message_id: message.id,
        category: :bet,
        created_by: "bot"
      })

    {:ok, _} =
      Repo.insert(%Action{
        kind: :delete_message,
        member_id: member.id,
        message_id: message.id,
        group_jid: "g@g.us",
        created_by: "bot"
      })

    member = Member |> Repo.get!(member.id) |> Repo.preload([:messages, :infringements, :actions])

    assert [%Message{id: "MSG1", status: :pending, sender_is_admin: false}] = member.messages
    assert [%Infringement{category: :bet, message_id: "MSG1"}] = member.infringements
    assert [%Action{kind: :delete_message, status: :pending, message_id: "MSG1"}] = member.actions
    assert member.status == :active
  end

  test "duplicate member jid is rejected via the changeset" do
    {:ok, _} = insert_member()
    assert {:error, changeset} = insert_member()
    assert %{jid: ["has already been taken"]} = errors_on(changeset)
  end
end
