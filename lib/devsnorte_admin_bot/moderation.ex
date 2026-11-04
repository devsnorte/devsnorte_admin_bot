defmodule DevsnorteAdminBot.Moderation do
  @moduledoc """
  Moderation context. `ingest/1` is the entry point for messages delivered by the wa-bridge.
  """

  alias Ecto.Multi
  alias DevsnorteAdminBot.Moderation.{Member, Message, ModerateWorker}
  alias DevsnorteAdminBot.Repo

  @message_fields [
    :id,
    :group_jid,
    :member_id,
    :sender_is_admin,
    :kind,
    :text,
    :sent_at,
    :status
  ]

  @doc """
  Stores the sender and the message, and enqueues classification, in one transaction.

  Returns `{:ok, :new}`, `{:ok, :duplicate}` (bridge redelivery; nothing enqueued) or
  `{:error, changeset}`.
  """
  @spec ingest(map()) :: {:ok, :new | :duplicate} | {:error, Ecto.Changeset.t()}
  def ingest(attrs) do
    Multi.new()
    |> Multi.insert(:member, member_changeset(attrs),
      on_conflict: {:replace, [:name, :phone, :updated_at]},
      conflict_target: :jid,
      returning: true
    )
    |> Multi.run(:message, fn _repo, %{member: member} -> insert_message(attrs, member) end)
    |> Multi.run(:job, fn _repo, %{message: outcome} -> enqueue(outcome) end)
    |> Repo.transaction()
    |> case do
      {:ok, %{job: outcome}} -> {:ok, outcome}
      {:error, _step, %Ecto.Changeset{} = changeset, _changes} -> {:error, changeset}
    end
  end

  defp member_changeset(attrs) do
    Member.changeset(%Member{}, %{
      "jid" => attrs["sender_jid"],
      "phone" => attrs["sender_phone"],
      "name" => attrs["sender_name"]
    })
  end

  # insert_all reports the number of rows actually written, which is the only reliable
  # "was it new?" signal: with ON CONFLICT DO NOTHING, a plain insert/2 still returns
  # {:ok, struct} for a row that was skipped.
  defp insert_message(attrs, member) do
    changeset = Message.ingest_changeset(%Message{}, Map.put(attrs, "member_id", member.id))

    if changeset.valid? do
      now = DateTime.utc_now(:second)

      row =
        changeset
        |> Ecto.Changeset.apply_changes()
        |> Map.take(@message_fields)
        |> Map.merge(%{inserted_at: now, updated_at: now})

      {count, _} =
        Repo.insert_all(Message, [row], on_conflict: :nothing, conflict_target: :id)

      {:ok, {if(count == 1, do: :new, else: :duplicate), changeset.changes.id}}
    else
      {:error, changeset}
    end
  end

  defp enqueue({:duplicate, _id}), do: {:ok, :duplicate}

  defp enqueue({:new, id}) do
    with {:ok, _job} <- Oban.insert(ModerateWorker.new(%{message_id: id})), do: {:ok, :new}
  end
end
