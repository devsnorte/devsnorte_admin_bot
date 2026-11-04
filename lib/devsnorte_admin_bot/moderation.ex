defmodule DevsnorteAdminBot.Moderation do
  @moduledoc """
  Moderation context. `ingest/1` is the entry point for messages delivered by the wa-bridge.
  """

  import Ecto.Query, only: [from: 2]

  require Logger

  alias Ecto.Multi

  alias DevsnorteAdminBot.Moderation.{
    Action,
    ActionWorker,
    Infringement,
    Member,
    Message,
    MessageMedia,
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
    :sales,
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

  # sent_at stays the original; the edit's own timestamp is not the message's. Edits never
  # touch the stored media: the original image stays with the message.
  defp apply_edit(message, attrs) do
    attrs =
      attrs |> Map.drop(["sent_at", "media"]) |> Map.put("member_id", message.member_id)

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
    |> Multi.run(:media, fn _repo, %{message: outcome} -> insert_media(outcome) end)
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

      outcome = if(count == 1, do: :new, else: :duplicate)
      {:ok, {outcome, changeset.changes.id, changeset.changes[:incoming_media] || []}}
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
  @spec apply_verdict(%Message{}, map() | nil, map(), String.t()) ::
          {:ok, Policy.outcome() | :stale} | {:error, term()}
  def apply_verdict(%Message{} = message, screen, verdict, actor) do
    Multi.new()
    |> verdict_steps(message, screen, verdict, actor, true)
    |> run_verdict()
  end

  # `downgrade?` is false only for a review an admin confirmed: the unknown-admin downgrade
  # exists to ask a human, and the human has answered.
  defp verdict_steps(multi, message, screen, verdict, actor, downgrade?) do
    multi
    |> Multi.run(:decision, fn _repo, _changes ->
      {:ok, decide(message, verdict, active_strike_count(message.member_id), downgrade?)}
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
  end

  defp run_verdict(multi) do
    case Repo.transaction(multi) do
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
  defp decide(%Message{sender_is_admin: nil}, verdict, strikes, true) do
    case Policy.decide(verdict, strikes) do
      outcome when outcome in [:strike, :strike_and_ban, :ban] ->
        {:review, Map.put(verdict, "review_reason", "admin_status_unknown")}

      outcome ->
        {outcome, verdict}
    end
  end

  defp decide(_message, verdict, strikes, _downgrade?),
    do: {Policy.decide(verdict, strikes), verdict}

  defp active_strike_count(member_id) do
    cutoff = strike_cutoff()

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
    %Infringement{
      member_id: message.member_id,
      message_id: message.id,
      category: infringement_category(verdict["category"]),
      reason: verdict["reason_pt"],
      created_by: actor
    }
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.unique_constraint(:message_id)
    |> Repo.insert()
  end

  defp insert_infringement(_outcome, _message, _verdict, _actor), do: {:ok, nil}

  # Explicit mapping: verdicts are validated strings, never turned into atoms blindly.
  defp infringement_category("bet"), do: :bet
  defp infringement_category("piracy"), do: :piracy
  defp infringement_category("political"), do: :political
  defp infringement_category("conduct"), do: :conduct
  defp infringement_category("sales"), do: :sales

  defp action_kinds(:strike), do: [:delete_message]

  defp action_kinds(outcome) when outcome in [:strike_and_ban, :ban],
    do: [:delete_message, :remove_member]

  defp action_kinds(_none_or_review), do: []

  defp insert_actions(outcome, message, actor) do
    outcome
    |> action_kinds()
    |> reject_duplicate_removal(message.member_id)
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

  # An automatic ban must not queue a second removal for a member who is already gone or
  # already has one pending; the infringement and the message deletion still happen.
  defp reject_duplicate_removal(kinds, member_id) do
    if removal_redundant?(member_id), do: List.delete(kinds, :remove_member), else: kinds
  end

  defp removal_redundant?(member_id) do
    Repo.exists?(from(m in Member, where: m.id == ^member_id and m.status == :removed)) or
      Repo.exists?(
        from(a in Action,
          where: a.member_id == ^member_id and a.kind == :remove_member and a.status == :pending
        )
      )
  end

  ## Dashboard

  @doc "Subscribes the caller to `{:moderation, :changed}` broadcasts."
  def subscribe, do: Phoenix.PubSub.subscribe(@pubsub, @topic)

  @doc "Members with `active_strikes` (in the strike window) and `total_strikes`, voided excluded."
  def list_members do
    counts = from(i in Infringement, where: is_nil(i.voided_at), group_by: i.member_id)

    active =
      from(i in counts,
        where: i.inserted_at >= ^strike_cutoff(),
        select: %{member_id: i.member_id, n: count(i.id)}
      )

    total = from(i in counts, select: %{member_id: i.member_id, n: count(i.id)})

    Repo.all(
      from(m in Member,
        left_join: a in subquery(active),
        on: a.member_id == m.id,
        left_join: t in subquery(total),
        on: t.member_id == m.id,
        order_by: [desc: coalesce(a.n, 0), desc: coalesce(t.n, 0), asc: m.name],
        select_merge: %{active_strikes: coalesce(a.n, 0), total_strikes: coalesce(t.n, 0)}
      )
    )
  end

  @doc "A member with infringements, messages (last 50) and actions, each newest first."
  def get_member!(id) do
    infringements =
      from(i in Infringement,
        order_by: [desc: i.inserted_at, desc: i.id],
        preload: [message: :media]
      )

    messages =
      from(m in Message,
        order_by: [desc: m.sent_at, desc: m.inserted_at],
        limit: 50,
        preload: :media
      )

    actions = from(a in Action, order_by: [desc: a.inserted_at, desc: a.id])

    Member
    |> Repo.get!(id)
    |> Repo.preload(infringements: infringements, messages: messages, actions: actions)
  end

  @doc "`{mime, binary}` of one image of a message (`position` from 0), or nil."
  def get_media(message_id, position) do
    Repo.one(
      from(mm in MessageMedia,
        where: mm.message_id == ^message_id and mm.position == ^position,
        select: {mm.mime, mm.data}
      )
    )
  end

  @doc "All images of a message as `%{mime:, data:}`, in position order (blobs included)."
  def list_media(message_id) do
    Repo.all(
      from(mm in MessageMedia,
        where: mm.message_id == ^message_id,
        order_by: mm.position,
        select: %{mime: mm.mime, data: mm.data}
      )
    )
  end

  def review_count, do: Repo.aggregate(from(m in Message, where: m.status == :review), :count)

  def list_review do
    Repo.all(
      from(m in Message,
        where: m.status == :review,
        order_by: [desc: m.sent_at, desc: m.inserted_at],
        preload: [:member, :media]
      )
    )
  end

  def list_actions(limit \\ 200) do
    Repo.all(
      from(a in Action,
        order_by: [desc: a.inserted_at, desc: a.id],
        limit: ^limit,
        preload: :member
      )
    )
  end

  defp strike_cutoff,
    do: DateTime.add(DateTime.utc_now(:second), -Policy.strike_window_days(), :day)

  @doc "Annuls a strike. `{:error, :already_voided | :not_found}` otherwise."
  def void_infringement(id, actor) do
    query = from(i in Infringement, where: i.id == ^id and is_nil(i.voided_at))
    now = DateTime.utc_now(:second)

    case Repo.update_all(query, set: [voided_at: now, voided_by: actor, updated_at: now]) do
      {1, _} ->
        broadcast_changed()
        :ok

      {0, _} ->
        if Repo.get(Infringement, id), do: {:error, :already_voided}, else: {:error, :not_found}
    end
  end

  @doc """
  Queues removal of a member from the group of their latest message. Refuses
  (`:not_found | :already_removed | :ban_pending | :no_messages`) rather than double-banning.
  """
  def ban_member(member_id, actor) do
    Multi.new()
    |> Multi.run(:group_jid, fn _repo, _changes -> ban_target(member_id) end)
    |> Multi.insert(:action, fn %{group_jid: group_jid} ->
      %Action{
        kind: :remove_member,
        group_jid: group_jid,
        member_id: member_id,
        created_by: actor
      }
    end)
    |> Multi.run(:job, fn _repo, %{action: action} ->
      Oban.insert(ActionWorker.new(%{action_id: action.id}))
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{action: action}} ->
        broadcast_changed()
        {:ok, action}

      {:error, _step, reason, _changes} ->
        {:error, reason}
    end
  end

  defp ban_target(member_id) do
    case Repo.get(Member, member_id) do
      nil -> {:error, :not_found}
      %Member{status: :removed} -> {:error, :already_removed}
      %Member{} -> ban_group(member_id)
    end
  end

  defp ban_group(member_id) do
    pending =
      from(a in Action,
        where: a.member_id == ^member_id and a.kind == :remove_member and a.status == :pending
      )

    last_group =
      from(m in Message,
        where: m.member_id == ^member_id,
        order_by: [desc: m.sent_at, desc: m.inserted_at],
        limit: 1,
        select: m.group_jid
      )

    cond do
      Repo.exists?(pending) -> {:error, :ban_pending}
      group_jid = Repo.one(last_group) -> {:ok, group_jid}
      true -> {:error, :no_messages}
    end
  end

  @doc """
  An admin confirms a `:review` message: it is re-resolved as a high-confidence verdict with
  Claude's category, and the unknown-admin downgrade is skipped (the admin is the answer to
  that question). `{:error, :not_in_review | :no_category | :not_found}` otherwise.
  """
  def confirm_review(message_id, actor) do
    case Repo.get(Message, message_id) do
      nil ->
        {:error, :not_found}

      %Message{status: :review, verdict: %{"category" => category} = verdict} = message
      when category != "none" ->
        confirmed =
          verdict
          |> Map.delete("review_reason")
          |> Map.merge(%{"violation" => true, "confidence" => "high", "confirmed_by" => actor})

        Multi.new()
        |> Multi.run(:reopen, fn _repo, _changes -> reopen(message) end)
        |> verdict_steps(%{message | status: :pending}, nil, confirmed, actor, false)
        |> run_verdict()

      %Message{status: :review} ->
        {:error, :no_category}

      %Message{} ->
        {:error, :not_in_review}
    end
  end

  defp reopen(message) do
    query = from(m in Message, where: m.id == ^message.id and m.status == :review)

    case Repo.update_all(query, set: [status: :pending]) do
      {1, _} -> {:ok, :reopened}
      {0, _} -> {:error, :not_in_review}
    end
  end

  @doc "An admin rules a `:review` message harmless; who is recorded in the verdict."
  def dismiss_review(message_id, actor) do
    case Repo.get(Message, message_id) do
      nil ->
        {:error, :not_found}

      %Message{status: :review} = message ->
        verdict = Map.put(message.verdict || %{}, "dismissed_by", actor)
        query = from(m in Message, where: m.id == ^message.id and m.status == :review)
        changes = [status: :ok, verdict: verdict, updated_at: DateTime.utc_now(:second)]

        case Repo.update_all(query, set: changes) do
          {1, _} ->
            broadcast_changed()
            :ok

          {0, _} ->
            {:error, :not_in_review}
        end

      %Message{} ->
        {:error, :not_in_review}
    end
  end

  @doc "Requeues a `:failed` action. `{:error, :not_failed}` for any other status."
  def retry_action(action_id, actor) do
    query = from(a in Action, where: a.id == ^action_id and a.status == :failed)

    Multi.new()
    |> Multi.run(:reset, fn _repo, _changes ->
      case Repo.update_all(query, set: [status: :pending, error: nil]) do
        {1, _} -> {:ok, :reset}
        {0, _} -> {:error, :not_failed}
      end
    end)
    |> Multi.run(:job, fn _repo, _changes ->
      Oban.insert(ActionWorker.new(%{action_id: action_id}))
    end)
    |> Repo.transaction()
    |> case do
      {:ok, _changes} ->
        Logger.info("action #{action_id} retried by #{actor}")
        broadcast_changed()
        :ok

      {:error, _step, reason, _changes} ->
        {:error, reason}
    end
  end

  # The Jev reply holds atoms (values and keys) and nested maps. Jason encodes all of them, so
  # the column reads back with string keys and string values.
  defp screen_change(nil), do: []
  defp screen_change(reply), do: [screen: Map.take(reply, @screen_keys)]

  defp broadcast_changed, do: Phoenix.PubSub.broadcast(@pubsub, @topic, {:moderation, :changed})

  # Only a freshly inserted message stores media: a redelivery or edit never replaces it.
  defp insert_media({:new, id, [_ | _] = rows}) do
    rows = Enum.map(rows, &Map.put(&1, :message_id, id))
    {count, _} = Repo.insert_all(MessageMedia, rows)
    {:ok, count}
  end

  defp insert_media(_outcome), do: {:ok, 0}

  defp enqueue({:duplicate, _id, _media}), do: {:ok, :duplicate}

  defp enqueue({:new, id, _media}) do
    with {:ok, _job} <- Oban.insert(ModerateWorker.new(%{message_id: id})), do: {:ok, :new}
  end
end
