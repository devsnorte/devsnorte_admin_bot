defmodule DevsnorteAdminBot.Appeals do
  import Ecto.Query
  alias DevsnorteAdminBot.{Appeal, Audit, Repo, Roles}
  alias DevsnorteAdminBot.Moderation.Infringement
  alias DevsnorteAdminBot.Enforcement.Eligibility

  @public %{
    bet: "Divulgação de apostas.",
    piracy: "Compartilhamento de conteúdo sem autorização.",
    political: "Publicação de conteúdo político.",
    conduct: "Violação das regras de convivência.",
    sales: "Divulgação comercial sem autorização confirmada.",
    group_status: "Publicação de Status sem autorização confirmada.",
    sound_sticker: "Envio de figurinha com som.",
    voice_note: "Envio de mensagem de voz.",
    audio: "Envio de arquivo de áudio."
  }
  defp owned(jids) do
    members = from i in "member_identities", where: i.jid in ^jids, select: i.member_id

    from i in Infringement,
      join: m in assoc(i, :member),
      where: m.jid in ^jids or i.member_id in subquery(members)
  end

  def history(jids, cursor) do
    query =
      from i in owned(jids),
        left_join: a in Appeal,
        on: a.infringement_id == i.id,
        order_by: [desc: i.id],
        limit: 21,
        select: %{
          id: i.id,
          category: i.category,
          inserted_at: i.inserted_at,
          appeal: a.request,
          requested: not is_nil(a.id),
          response: a.response,
          voided_at: i.voided_at,
          upheld_at: i.upheld_at
        }

    query =
      case parse_id(cursor) do
        {:ok, id} -> where(query, [i], i.id < ^id)
        _ -> query
      end

    {items, more} = query |> Repo.all() |> Enum.split(20)
    page = Enum.map(items, &Map.put(&1, :public_reason, Map.fetch!(@public, &1.category)))
    {page, if(more != [], do: List.last(page).id)}
  end

  defp parse_id(id) when is_binary(id) and byte_size(id) <= 19 do
    case Integer.parse(id) do
      {n, ""} when n > 0 and n <= 9_223_372_036_854_775_807 -> {:ok, n}
      _ -> :error
    end
  end

  defp parse_id(id) when is_integer(id) and id > 0, do: {:ok, id}
  defp parse_id(_), do: :error

  def request(jids, id, reason) when is_binary(reason) and byte_size(reason) <= 4000 do
    reason = String.trim(reason)

    with {:ok, id} <- parse_id(id),
         true <- String.valid?(reason) and String.length(reason) in 1..1000 do
      transact(fn ->
        now = DateTime.utc_now(:second)

        query =
          from i in owned(jids),
            where: i.id == ^id and is_nil(i.voided_at) and is_nil(i.appealed_at)

        if Repo.exists?(query) do
          Repo.insert!(%Appeal{infringement_id: id, request: reason, inserted_at: now})

          Repo.update_all(from(i in Infringement, where: i.id == ^id),
            set: [appealed_at: now, updated_at: now]
          )

          Audit.record("member", "appeal.request", id)
        else
          Repo.rollback(:not_in_review)
        end
      end)
    else
      _ -> {:error, :invalid}
    end
  end

  def request(_, _, _), do: {:error, :invalid}

  def pending do
    from i in Infringement,
      join: a in Appeal,
      on: a.infringement_id == i.id,
      where: is_nil(a.decision) and is_nil(i.voided_at)
  end

  def list do
    Repo.all(
      from [i, a] in pending(),
        order_by: a.inserted_at,
        select_merge: %{appeal: a.request},
        preload: [:member, message: :media]
    )
  end

  def decide(id, decision, actor) when decision in ["void", "uphold", "annul"] do
    with true <- Roles.allowed?(actor, :review), {:ok, id} <- parse_id(id) do
      transact(fn ->
        strike = Repo.get(Infringement, id) || Repo.rollback(:not_found)
        appeal = Repo.get_by(Appeal, infringement_id: id)
        open = appeal && is_nil(appeal.decision)
        if decision != "annul" and !open, do: Repo.rollback(:not_in_review)
        if strike.voided_at, do: Repo.rollback(:already_voided)
        now = DateTime.utc_now(:second)
        upheld = decision == "uphold"

        fields =
          if upheld,
            do: [upheld_at: now, upheld_by: actor],
            else: [voided_at: now, voided_by: actor]

        Repo.update!(Ecto.Changeset.change(strike, fields))

        if open do
          response =
            if upheld,
              do: "A moderação revisou o pedido e manteve a infração.",
              else: "A moderação anulou a infração. Ela deixou de contar para o limite."

          Repo.update!(
            Ecto.Changeset.change(appeal,
              decision: if(upheld, do: "uphold", else: "void"),
              reviewer: actor,
              decided_at: now,
              response: response
            )
          )
        end

        unless upheld, do: Eligibility.reconcile(strike, actor)
        Audit.record(actor, "infringement." <> decision, id)
      end)
    else
      false -> {:error, :forbidden}
      _ -> {:error, :not_found}
    end
  end

  defp transact(fun) do
    case Repo.transaction(fun, mode: :immediate) do
      {:ok, :ok} ->
        Phoenix.PubSub.broadcast(DevsnorteAdminBot.PubSub, "moderation", {:moderation, :changed})

      other ->
        other
    end
  end
end
