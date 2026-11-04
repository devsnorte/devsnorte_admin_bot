defmodule DevsnorteAdminBot.Moderation do
  @moduledoc """
  Moderation context. `ingest/1` is the entry point for messages delivered by the wa-bridge.
  """

  import Ecto.Query, only: [from: 2]

  alias Ecto.Multi

  alias DevsnorteAdminBot.Moderation.{
    Action,
    ActionWorker,
    Infringement,
    Member,
    Message,
    ModerateWorker,
    Policy
  }

  alias DevsnorteAdminBot.Repo

  @pubsub DevsnorteAdminBot.PubSub
  @topic "moderation"

  @screen_keys [
    :category,
    :bet,
    :piracy,
    :political,
    :conduct,
    :confidence,
    :probabilities,
    :model
  ]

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

  When `"edited"` is true (the bridge re-sends an edit under the original id):
  an unknown id is ingested as new; a `:violation` message is already punished, so only its
  text is refreshed (`{:ok, :edit_ignored}`); any other message is reset to `:pending` with the
  new content and a fresh `ModerateWorker` job (`{:ok, :edited}`).
  """
  @spec ingest(map()) ::
          {:ok, :new | :duplicate | :edited | :edit_ignored} | {:error, Ecto.Changeset.t()}
  def ingest(attrs) do
    {edited, attrs} = Map.pop(attrs, "edited", false)

    if edited == true, do: ingest_edit(attrs), else: ingest_new(attrs)
  end

  defp ingest_edit(attrs) do
    Repo.transaction(fn ->
      case Repo.get(Message, attrs["id"]) do
        nil -> :not_found
        message -> apply_edit(message, attrs)
      end
    end)
    |> case do
      {:ok, :not_found} -> ingest_new(attrs)
      {:ok, outcome} -> broadcast_edit(outcome)
      {:error, %Ecto.Changeset{} = changeset} -> {:error, changeset}
    end
  end

  # sent_at stays the original; the edit's own timestamp is not the message's.
  defp apply_edit(message, attrs) do
    attrs = attrs |> Map.delete("sent_at") |> Map.put("member_id", message.member_id)
    changeset = Message.ingest_changeset(message, attrs)

    if changeset.valid?, do: persist_edit(message, changeset), else: Repo.rollback(changeset)
  end

  # Already punished: keep the latest text for the dashboard, never re-moderate.
  defp persist_edit(%Message{status: :violation} = message, changeset) do
    message |> Ecto.Changeset.change(Map.take(changeset.changes, [:text])) |> Repo.update!()
    :edit_ignored
  end

  defp persist_edit(message, changeset) do
    changeset
    |> Ecto.Changeset.change(status: :pending, screen: nil, verdict: nil)
    |> Repo.update!()

    case Oban.insert(ModerateWorker.new(%{message_id: message.id})) do
      {:ok, _job} -> :edited
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp broadcast_edit(outcome) do
    broadcast_changed()
    {:ok, outcome}
  end

  defp ingest_new(attrs) do
    Multi.new()
    |> Multi.insert(:member, member_changeset(attrs),
      on_conflict: member_upsert(),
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

  # Name follows the latest push name. WhatsApp often addresses senders by LID with no phone
  # alternate, so a null incoming phone must never erase a known one. Status is never touched.
  defp member_upsert do
    from(m in Member,
      update: [
        set: [
          name: fragment("excluded.name"),
          phone: fragment("coalesce(excluded.phone, ?)", m.phone),
          updated_at: fragment("excluded.updated_at")
        ]
      ]
    )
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

  @doc """
  Sets a terminal status on a message (optionally storing the Jev `screen:` reply) and
  broadcasts the change.

  The write is a compare-and-set against the message as it was classified (see
  `guarded_update/2`). Returns `{:ok, :stale}` and writes nothing when an edit landed
  meanwhile: the edit already enqueued a fresh job for the new text.
  """
  @spec finish(%Message{}, atom(), keyword()) :: {:ok, %Message{} | :stale}
  def finish(%Message{} = message, status, extra \\ []) do
    case guarded_update(message, [status: status] ++ screen_change(extra[:screen])) do
      {:ok, message} ->
        broadcast_changed()
        {:ok, message}

      {:error, :stale} ->
        {:ok, :stale}
    end
  end

  # Compare-and-set: applies only if the row is still :pending with the text that was
  # classified. An edit resets status to :pending but changes the text, so the text check is
  # what catches it (and the status check catches any other concurrent resolution).
  defp guarded_update(%Message{} = message, changes) do
    query =
      from(m in Message, where: m.id == ^message.id and m.status == :pending)
      |> same_text(message.text)

    case Repo.update_all(query, set: changes ++ [updated_at: DateTime.utc_now(:second)]) do
      {1, _} -> {:ok, struct(message, changes)}
      {0, _} -> {:error, :stale}
    end
  end

  defp same_text(query, nil), do: from(m in query, where: is_nil(m.text))
  defp same_text(query, text), do: from(m in query, where: m.text == ^text)

  @doc """
  Turns a Claude verdict into a stored outcome. `Policy.decide/2` is the only decision maker.

  One transaction: strike count, message update, infringement, actions and their
  `ActionWorker` jobs, so the jobs exist only if the transaction commits.
  Returns `{:ok, outcome}`, or `{:ok, :stale}` (everything rolled back) when the message was
  edited since it was classified.
  """
  @spec apply_verdict(%Message{}, map(), map(), String.t()) ::
          {:ok, Policy.outcome() | :stale} | {:error, term()}
  def apply_verdict(%Message{} = message, screen, verdict, actor) do
    Multi.new()
    |> Multi.run(:decision, fn _repo, _changes ->
      {:ok, decide(message, verdict, active_strike_count(message.member_id))}
    end)
    |> Multi.run(:message, fn _repo, %{decision: {outcome, verdict}} ->
      guarded_update(
        message,
        [status: outcome_status(outcome), verdict: verdict] ++ screen_change(screen)
      )
    end)
    |> Multi.run(:infringement, fn _repo, %{decision: {outcome, verdict}} ->
      insert_infringement(outcome, message, verdict, actor)
    end)
    |> Multi.run(:actions, fn _repo, %{decision: {outcome, _verdict}} ->
      insert_actions(outcome, message, actor)
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{decision: {outcome, _verdict}}} ->
        broadcast_changed()
        {:ok, outcome}

      {:error, :message, :stale, _changes} ->
        {:ok, :stale}

      {:error, _step, reason, _changes} ->
        {:error, reason}
    end
  end

  # Policy stays pure. If we cannot tell whether the sender is an admin, a punishing outcome
  # becomes :review (a human decides) and the verdict records why.
  defp decide(%Message{sender_is_admin: nil}, verdict, strikes) do
    case Policy.decide(verdict, strikes) do
      outcome when outcome in [:strike, :strike_and_ban, :ban] ->
        {:review, Map.put(verdict, "review_reason", "admin_status_unknown")}

      outcome ->
        {outcome, verdict}
    end
  end

  defp decide(_message, verdict, strikes), do: {Policy.decide(verdict, strikes), verdict}

  defp active_strike_count(member_id) do
    cutoff = DateTime.add(DateTime.utc_now(:second), -Policy.strike_window_days(), :day)

    Repo.aggregate(
      from(i in Infringement,
        where: i.member_id == ^member_id and is_nil(i.voided_at) and i.inserted_at >= ^cutoff
      ),
      :count
    )
  end

  defp outcome_status(:none), do: :ok
  defp outcome_status(:review), do: :review
  defp outcome_status(_strike_or_ban), do: :violation

  defp insert_infringement(outcome, message, verdict, actor)
       when outcome in [:strike, :strike_and_ban, :ban] do
    Repo.insert(%Infringement{
      member_id: message.member_id,
      message_id: message.id,
      category: String.to_existing_atom(verdict["category"]),
      reason: verdict["reason_pt"],
      created_by: actor
    })
  end

  defp insert_infringement(_outcome, _message, _verdict, _actor), do: {:ok, nil}

  defp action_kinds(:strike), do: [:delete_message]

  defp action_kinds(outcome) when outcome in [:strike_and_ban, :ban],
    do: [:delete_message, :remove_member]

  defp action_kinds(_none_or_review), do: []

  defp insert_actions(outcome, message, actor) do
    outcome
    |> action_kinds()
    |> Enum.reduce_while({:ok, []}, fn kind, {:ok, acc} ->
      with {:ok, action} <-
             Repo.insert(%Action{
               kind: kind,
               group_jid: message.group_jid,
               member_id: message.member_id,
               message_id: message.id,
               created_by: actor
             }),
           {:ok, _job} <- Oban.insert(ActionWorker.new(%{action_id: action.id})) do
        {:cont, {:ok, [action | acc]}}
      else
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  # The Jev reply holds atoms (values and keys) and nested maps. Jason encodes all of them, so
  # the column reads back with string keys and string values.
  defp screen_change(nil), do: []
  defp screen_change(reply), do: [screen: Map.take(reply, @screen_keys)]

  defp broadcast_changed, do: Phoenix.PubSub.broadcast(@pubsub, @topic, {:moderation, :changed})

  defp enqueue({:duplicate, _id}), do: {:ok, :duplicate}

  defp enqueue({:new, id}) do
    with {:ok, _job} <- Oban.insert(ModerateWorker.new(%{message_id: id})), do: {:ok, :new}
  end
end
