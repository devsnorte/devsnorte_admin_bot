defmodule DevsnorteAdminBot.Moderation do
  @moduledoc """
  Moderation context. `ingest/1` is the entry point for messages delivered by the wa-bridge.
  """

  import Ecto.Query, only: [from: 2, dynamic: 1, dynamic: 2]

  require Logger

  alias Ecto.Multi
  alias DevsnorteAdminBot.{Appeals, Roles, Audit, Identity.Membership}

  alias DevsnorteAdminBot.Moderation.{
    AIInput,
    Action,
    ActionWorker,
    Infringement,
    Judge,
    Member,
    Message,
    MessageMedia,
    ModerateWorker,
    Policy,
    ReviewFeedback,
    StickerSpam,
    StrikeWarnings
  }

  alias DevsnorteAdminBot.{Privacy.Redactor, Rankings, RankingTopicWorker, Repo}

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

  @doc """
  Stores each delivery and its classification job atomically. Edits use the original
  WhatsApp message ID. Older edits and original redeliveries cannot replace newer
  content. A late original supplies its timestamp and media to an edit received first.
  """
  @spec ingest(map()) ::
          {:ok, :new | :duplicate | :edited | :edit_ignored} | {:error, Ecto.Changeset.t()}
  def ingest(attrs) do
    edited? = attrs["edited"] == true

    attrs =
      if edited? do
        attrs |> Map.delete("media") |> Map.put_new("edited_at", attrs["sent_at"])
      else
        Map.delete(attrs, "edited_at")
      end

    # The member upsert takes the SQLite write lock before looking up the message,
    # so competing originals and edits reconcile against the last committed delivery.
    Multi.new()
    |> Multi.insert(:member, fn _ -> member_changeset(attrs) end,
      on_conflict: member_upsert(),
      conflict_target: :jid,
      returning: true
    )
    |> Multi.run(:delivery, fn _repo, %{member: member} ->
      changeset =
        Message.ingest_changeset(
          %Message{member_id: member.id, sender_jid: attrs["sender_jid"]},
          attrs
        )

      changeset =
        if edited?, do: Ecto.Changeset.validate_required(changeset, :edited_at), else: changeset

      with {:ok, incoming} <- Ecto.Changeset.apply_action(changeset, :insert) do
        Membership.observe(member, incoming.group_jid, [incoming.sender_jid, attrs["sender_alt"]])
        Membership.restore(member, incoming.group_jid, incoming.sent_at)
        reconcile(Repo.get(Message, incoming.id), incoming, edited?)
      end
    end)
    |> Repo.transaction(mode: :immediate)
    |> case do
      {:ok, %{delivery: outcome}} ->
        if outcome in [:edited, :edit_ignored], do: broadcast_changed()
        {:ok, outcome}

      {:error, _step, reason, _changes} ->
        {:error, reason}
    end
  end

  defp reconcile(nil, incoming, edited?) do
    message = Repo.insert!(%{incoming | awaiting_original: edited?})
    insert_media(message.id, incoming.incoming_media)

    with {:ok, _} <- sticker_actions(message, edited?) do
      enqueue(message, :new)
    end
  end

  defp reconcile(message, incoming, _edited?)
       when message.member_id != incoming.member_id or message.group_jid != incoming.group_jid do
    {:error,
     Ecto.Changeset.add_error(
       Ecto.Changeset.change(message),
       :id,
       "belongs to another sender or group"
     )}
  end

  defp reconcile(message, incoming, true) do
    if message.edited_at && DateTime.compare(incoming.edited_at, message.edited_at) != :gt do
      {:ok, :duplicate}
    else
      changes = [text: incoming.text, edited_at: incoming.edited_at]

      if message.status == :violation do
        Repo.update!(Ecto.Changeset.change(message, changes))
        {:ok, :edit_ignored}
      else
        reclassify(
          message,
          changes ++ [sender_is_admin: incoming.sender_is_admin, kind: incoming.kind]
        )
      end
    end
  end

  defp reconcile(message, incoming, false) do
    # Older releases stored the edit time as sent_at when an edit arrived first.
    legacy_placeholder? =
      is_nil(message.edited_at) and DateTime.before?(incoming.sent_at, message.sent_at)

    if message.awaiting_original or legacy_placeholder? do
      changes = [
        sent_at: incoming.sent_at,
        sender_jid: incoming.sender_jid,
        awaiting_original: false,
        edited_at:
          message.edited_at ||
            DateTime.from_unix!(DateTime.to_unix(message.sent_at, :microsecond), :microsecond)
      ]

      added = insert_media(message.id, incoming.incoming_media)

      if added > 0 and message.status != :violation do
        reclassify(message, changes)
      else
        restored =
          Repo.update!(Ecto.Changeset.change(message, reset_ranking_topic(message, changes)))

        RankingTopicWorker.enqueue(restored)
        {:ok, :edit_ignored}
      end
    else
      {:ok, :duplicate}
    end
  end

  defp sticker_actions(_message, true), do: {:ok, []}

  defp sticker_actions(message, false) do
    case StickerSpam.action(message) do
      nil -> {:ok, []}
      kind -> queue_actions([kind], message, "bot")
    end
  end

  defp reclassify(message, changes) do
    changes =
      changes ++ [revision: message.revision + 1, status: :pending, screen: nil, verdict: nil]

    message
    |> Ecto.Changeset.change(reset_ranking_topic(message, changes))
    |> Repo.update!()
    |> enqueue(:edited)
  end

  defp reset_ranking_topic(%Message{ranking_topic: :legacy}, changes), do: changes
  defp reset_ranking_topic(_message, changes), do: Keyword.put(changes, :ranking_topic, nil)

  # Name follows the latest push name. WhatsApp often addresses senders by LID with no phone
  # alternate, so a null incoming phone must never erase a known one. Status is never touched
  # here: only `Membership.restore/3` can tell a return from a late delivery.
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
      "jid" => Membership.canonical(attrs["sender_jid"], attrs["sender_alt"]),
      "phone" => attrs["sender_phone"],
      "name" => attrs["sender_name"]
    })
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
    update = fn -> guarded_update(message, [status: status] ++ screen_change(extra[:screen])) end

    case Repo.transact(update, mode: :immediate) do
      {:ok, message} ->
        broadcast_changed()
        {:ok, message}

      {:error, :stale} ->
        {:ok, :stale}
    end
  end

  # The revision covers text, kind, role, and media changes in one predicate.
  defp guarded_update(%Message{} = message, changes) do
    query =
      from(m in Message,
        where: m.id == ^message.id and m.status == :pending and m.revision == ^message.revision
      )

    case Repo.update_all(query, set: changes ++ [updated_at: DateTime.utc_now(:second)]) do
      {1, _} ->
        updated = struct(message, changes)
        RankingTopicWorker.enqueue(updated)
        {:ok, updated}

      {0, _} ->
        {:error, :stale}
    end
  end

  @doc """
  Applies `Policy.decide/3` and local review checks before storing an automatic verdict.

  One transaction: strike count, message update, infringement, actions and their
  `ActionWorker` jobs, so the jobs exist only if the transaction commits.
  Returns `{:ok, outcome}`, or `{:ok, :stale}` (everything rolled back) when the message was
  edited since it was classified.
  """
  @spec apply_verdict(%Message{}, map() | nil, map(), String.t()) ::
          {:ok, Policy.outcome() | :stale} | {:error, term()}
  def apply_verdict(%Message{} = message, screen, verdict, actor) do
    Multi.new()
    |> verdict_steps(message, screen, verdict, actor, :automatic)
    |> run_verdict()
  end

  # A human confirmation resolves the review, even when the original uncertainty remains.
  defp verdict_steps(multi, message, screen, verdict, actor, source) do
    multi
    |> Multi.run(:decision, fn _repo, _changes ->
      {:ok, decide(message, screen, verdict, source)}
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
    |> Multi.run(:actions, fn _repo, %{decision: {outcome, _verdict}, infringement: strike} ->
      if strike, do: Audit.record(actor, "strike.created", strike.id)
      queue_actions(action_kinds(outcome), message, actor, strike)
    end)
    |> Multi.run(:strike_warning, fn _repo, %{decision: {outcome, _verdict}} ->
      StrikeWarnings.after_verdict(outcome, message, actor)
    end)
  end

  defp run_verdict(multi) do
    case Repo.transaction(multi, mode: :immediate) do
      {:ok, %{decision: {outcome, _verdict}}} ->
        broadcast_changed()
        {:ok, outcome}

      {:error, :message, :stale, _changes} ->
        {:ok, :stale}

      {:error, _step, reason, _changes} ->
        {:error, reason}
    end
  end

  defp decide(message, screen, verdict, source) do
    outcome = Policy.decide(verdict, active_strike_count(message), source)

    with true <- source == :automatic and outcome in [:strike, :strike_and_ban, :ban],
         reason when is_binary(reason) <- ReviewFeedback.reason(message, verdict, screen) do
      {:review, Map.put(verdict, "review_reason", reason)}
    else
      _ -> {outcome, verdict}
    end
  end

  defp active_strike_count(message) do
    cutoff = strike_cutoff()

    Repo.aggregate(
      from(i in Infringement,
        join: m in Message,
        on: m.id == i.message_id and m.member_id == i.member_id,
        where:
          i.member_id == ^message.member_id and is_nil(i.voided_at) and i.inserted_at >= ^cutoff,
        where: m.group_jid == ^message.group_jid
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
      decision_source:
        cond do
          actor != "bot" -> "admin"
          message.kind in [:voice_note, :audio, :sound_sticker, :group_status] -> "rule"
          true -> "ai"
        end,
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
  defp infringement_category("audio"), do: :audio
  defp infringement_category("group_status"), do: :group_status
  defp infringement_category("voice_note"), do: :voice_note
  defp infringement_category("sound_sticker"), do: :sound_sticker

  defp action_kinds(:strike), do: [:delete_message]

  defp action_kinds(outcome) when outcome in [:strike_and_ban, :ban],
    do: [:delete_message, :remove_member]

  defp action_kinds(_none_or_review), do: []

  defp queue_actions(kinds, message, actor, strike \\ nil) do
    kinds
    |> reject_duplicate_removal(message.member_id, message.group_jid)
    |> Enum.reduce_while({:ok, []}, fn kind, {:ok, acc} ->
      with {:ok, action} <-
             Repo.insert(%Action{
               kind: kind,
               source: if(strike, do: :verdict, else: :stickers),
               infringement_id: strike && strike.id,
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
  defp reject_duplicate_removal(kinds, member_id, group) do
    if removal_redundant?(member_id, group), do: List.delete(kinds, :remove_member), else: kinds
  end

  defp removal_redundant?(member_id, group) do
    Membership.removed?(member_id, group) or
      Repo.exists?(
        from(a in Action,
          where:
            a.member_id == ^member_id and a.group_jid == ^group and a.kind == :remove_member and
              a.status in [:pending, :executing]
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

  @doc "Recent and related text from the same day in Belém, with request-local speaker labels."
  def conversation_context(%Message{} = message) do
    start = message.sent_at |> Rankings.local_date() |> Rankings.day_start()

    day =
      from m in Message,
        where: m.group_jid == ^message.group_jid,
        where: m.sent_at >= ^start and m.sent_at < ^message.sent_at,
        where: is_nil(m.edited_at) or m.edited_at < ^message.sent_at,
        where: fragment("length(CAST(? AS BLOB))", m.text) <= ^AIInput.max_bytes(),
        where: fragment("trim(?, char(9,10,13,32)) != ''", m.text),
        select: %{id: m.id, position: over(row_number(), order_by: [desc: m.sent_at, desc: m.id])}

    # Keep the last 40 together. Rank the other ten by shared words, author, then recency.
    query =
      from m in Message,
        join: d in subquery(day),
        on: d.id == m.id,
        order_by: [desc: d.position <= 40],
        order_by: ^[desc: shared_words(message.text)],
        order_by: [desc: m.member_id == ^message.member_id, asc: d.position],
        limit: 50,
        select: {d.position, m.member_id, m.sent_at, m.text}

    rows =
      query
      |> Repo.all(log: false)
      |> Enum.reject(fn {_, _, _, text} -> AIInput.review_reason(text) end)
      |> Enum.sort_by(&elem(&1, 0), :desc)

    {context, _} =
      Enum.map_reduce(rows, %{message.member_id => "autor"}, fn {_, id, at, text}, speakers ->
        speakers = Map.put_new(speakers, id, "participante_#{map_size(speakers)}")
        seconds_ago = DateTime.diff(message.sent_at, at)
        text = text |> Redactor.clean() |> String.slice(0, 400)
        {%{speaker: Map.fetch!(speakers, id), seconds_ago: seconds_ago, text: text}, speakers}
      end)

    context
  end

  defp shared_words(text) do
    Regex.scan(~r/\p{L}{5,}/u, String.slice(text || "", 0, 400))
    |> Enum.uniq()
    |> Enum.take(6)
    |> Enum.reduce(dynamic(^false), fn [word], matches ->
      dynamic([m], ^matches or like(fragment("substr(?, 1, 400)", m.text), ^"%#{word}%"))
    end)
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

  def member_history(jids), do: elem(Appeals.history(jids, nil), 0)
  defdelegate request_review(jids, id, reason, context \\ nil), to: Appeals, as: :request
  defdelegate list_appeals(), to: Appeals, as: :list
  defdelegate decide_appeal(id, decision, actor), to: Appeals, as: :decide

  def review_count do
    Repo.aggregate(from(m in Message, where: m.status == :review), :count) +
      Repo.aggregate(Appeals.pending(), :count)
  end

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
  def void_infringement(id, actor), do: Appeals.decide(id, "annul", actor)

  @doc """
  Queues removal of a member from the group of their latest message. Refuses
  (`:not_found | :already_removed | :ban_pending | :no_messages`) rather than double-banning.
  """
  def ban_member(member_id, actor) do
    if Roles.allowed?(actor, :admin),
      do: do_ban_member(member_id, actor),
      else: {:error, :forbidden}
  end

  defp do_ban_member(member_id, actor) do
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
        Audit.record(actor, "manual.removal", action.id)
        broadcast_changed()
        {:ok, action}

      {:error, _step, reason, _changes} ->
        {:error, reason}
    end
  end

  defp ban_target(member_id) do
    case Repo.get(Member, member_id) do
      nil -> {:error, :not_found}
      %Member{} -> ban_group(member_id)
    end
  end

  defp ban_group(member_id) do
    last_group =
      from(m in Message,
        where: m.member_id == ^member_id,
        order_by: [desc: m.sent_at, desc: m.inserted_at],
        limit: 1,
        select: m.group_jid
      )

    group = Repo.one(last_group)

    cond do
      is_nil(group) -> {:error, :no_messages}
      Membership.removed?(member_id, group) -> {:error, :already_removed}
      removal_redundant?(member_id, group) -> {:error, :ban_pending}
      true -> {:ok, group}
    end
  end

  @doc """
  An admin confirms a `:review` message without overwriting the original confidence.
  Returns `{:error, :not_in_review | :no_category | :not_found}` otherwise.
  """
  def confirm_review(message_id, actor, category \\ nil) do
    if Roles.allowed?(actor, :review),
      do: do_confirm_review(message_id, actor, category),
      else: {:error, :forbidden}
  end

  defp do_confirm_review(message_id, actor, selected) do
    case Repo.get(Message, message_id) do
      nil ->
        {:error, :not_found}

      %Message{status: :review, verdict: %{"category" => "none"}} = message ->
        if selected in Judge.categories() do
          confirm(
            message,
            %{"category" => selected, "reason_pt" => "Infração identificada pela moderação."},
            actor
          )
        else
          {:error, :no_category}
        end

      %Message{status: :review, verdict: %{"category" => category} = verdict} = message
      when is_nil(selected) and
             category in ~w(bet piracy political conduct sales audio voice_note sound_sticker group_status) ->
        confirm(message, verdict, actor)

      %Message{status: :review} ->
        {:error, :no_category}

      %Message{} ->
        {:error, :not_in_review}
    end
  end

  defp confirm(message, verdict, actor) do
    confirmed =
      verdict
      |> Map.delete("review_reason")
      |> Map.merge(%{"violation" => true, "confirmed_by" => actor})

    Multi.new()
    |> Multi.run(:reopen, fn _repo, _changes -> reopen(message) end)
    |> verdict_steps(%{message | status: :pending}, nil, confirmed, actor, :confirmed)
    |> run_verdict()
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
    if Roles.allowed?(actor, :review),
      do: do_dismiss_review(message_id, actor),
      else: {:error, :forbidden}
  end

  defp do_dismiss_review(message_id, actor) do
    case Repo.get(Message, message_id) do
      nil ->
        {:error, :not_found}

      %Message{status: :review} = message ->
        verdict = Map.put(message.verdict || %{}, "dismissed_by", actor)
        query = from(m in Message, where: m.id == ^message.id and m.status == :review)
        changes = [status: :ok, verdict: verdict, updated_at: DateTime.utc_now(:second)]

        update = fn ->
          case Repo.update_all(query, set: changes) do
            {1, _} ->
              Audit.record(actor, "review.dismissed", message_id)
              RankingTopicWorker.enqueue(%{message | status: :ok})
              {:ok, :dismissed}

            {0, _} ->
              {:error, :not_in_review}
          end
        end

        case Repo.transact(update, mode: :immediate) do
          {:ok, :dismissed} -> broadcast_changed()
          {:error, reason} -> {:error, reason}
        end

      %Message{} ->
        {:error, :not_in_review}
    end
  end

  @doc "Requeues a `:failed` action. `{:error, :not_failed}` for any other status."
  def retry_action(action_id, actor) do
    if Roles.allowed?(actor, :admin),
      do: do_retry_action(action_id, actor),
      else: {:error, :forbidden}
  end

  defp do_retry_action(action_id, actor) do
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
        Audit.record(actor, "action.retry", action_id)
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

  defp insert_media(id, [_ | _] = rows) do
    rows = Enum.map(rows, &Map.put(&1, :message_id, id))

    {count, _} =
      Repo.insert_all(MessageMedia, rows,
        on_conflict: :nothing,
        conflict_target: [:message_id, :position]
      )

    count
  end

  defp insert_media(_id, _rows), do: 0

  defp enqueue(message, outcome) do
    queue =
      if message.kind in [:sound_sticker, :voice_note, :audio, :group_status],
        do: :media_rules,
        else: :moderation

    with {:ok, _job} <- Oban.insert(ModerateWorker.new(%{message_id: message.id}, queue: queue)),
         do: {:ok, outcome}
  end
end
