defmodule DevsnorteAdminBot.Appeals do
  import Ecto.Query
  alias DevsnorteAdminBot.{Appeal, Audit, Repo, Roles}
  alias DevsnorteAdminBot.Moderation.{AIInput, Infringement, Policy, ReviewFeedback}
  alias DevsnorteAdminBot.Enforcement.Eligibility

  @public %{
    bet:
      "A mensagem foi interpretada como divulgação de apostas. Só conversar sobre uma loteria, por exemplo, é permitido.",
    piracy:
      "A mensagem foi marcada por possível compartilhamento de material sem autorização. Se o material é gratuito e de uma fonte oficial, você pode explicar de onde ele veio.",
    political:
      "A mensagem foi interpretada como conteúdo político. Notícias técnicas sobre regulação de tecnologia são permitidas.",
    conduct:
      "A mensagem foi marcada pela regra de convivência, que proíbe ataques pessoais, assédio, discriminação, ameaças e conteúdo sexual.",
    sales:
      "A mensagem foi entendida como uma oferta de venda. Para vender no grupo, é preciso combinar antes com os admins.",
    group_status:
      "Para publicar um Status no grupo, é preciso ter autorização prévia dos admins.",
    sound_sticker: "Detectei som na figurinha. No grupo, a gente só aceita figurinhas sem som.",
    voice_note: "O grupo não permite mensagens de voz. Você pode mandar o recado por escrito.",
    audio: "O grupo não permite arquivos de áudio. Você pode compartilhar o conteúdo por escrito."
  }

  defp owned(jids) do
    members = from i in "member_identities", where: i.jid in ^jids, select: i.member_id

    from i in Infringement,
      join: m in assoc(i, :member),
      where: m.jid in ^jids or i.member_id in subquery(members)
  end

  def recorded_at(at),
    do: Calendar.strftime(DateTime.add(at, -3, :hour), "%d/%m/%Y às %H:%M (Belém)")

  # Only fixed wording may leave the admin panel, even when the rationale quotes someone.
  defp public_reason(%{category: :conduct, reason: reason}) when is_binary(reason) do
    if ReviewFeedback.insult_only?(reason) do
      "A mensagem foi interpretada como uma ofensa a outra pessoa. Criticar uma ideia ou o código é permitido."
    else
      @public.conduct
    end
  end

  defp public_reason(item), do: Map.fetch!(@public, item.category)

  def explanation(jids) do
    latest =
      from i in owned(jids),
        order_by: [desc: i.id],
        limit: 1,
        select: map(i, [:inserted_at, :category, :reason, :voided_at, :upheld_at, :appealed_at])

    case Repo.one(latest) do
      nil ->
        "Oi! Não encontrei infrações para este WhatsApp. Se você recebeu um aviso por mandar várias figurinhas seguidas, esse aviso não conta como infração."

      item ->
        "Oi! A última infração que encontrei no seu histórico é de #{recorded_at(item.inserted_at)}. " <>
          public_reason(item) <> "\n\n" <> next_step(item)
    end
  end

  defp next_step(%{voided_at: at}) when not is_nil(at),
    do:
      "Desculpa pelo engano. Os admins já anularam essa infração e ela não conta mais para o limite."

  defp next_step(item) do
    cutoff = DateTime.add(DateTime.utc_now(:second), -Policy.strike_window_days(), :day)

    expired =
      if DateTime.before?(item.inserted_at, cutoff),
        do: "Ela já expirou e não conta mais para o limite. ",
        else: ""

    expired <>
      cond do
        item.upheld_at ->
          "Os admins analisaram seu pedido e mantiveram a infração. Você pode conferir a decisão no link abaixo."

        item.appealed_at ->
          "Seu pedido já está com os admins. Você pode acompanhar a decisão no link abaixo."

        true ->
          "Posso ter entendido errado. Se foi o caso, abra o link, toque em *Solicitar revisão* e conte aos admins o que estava acontecendo na conversa."
      end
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
          reason: i.reason,
          inserted_at: i.inserted_at,
          appeal: a.request,
          appeal_context: a.context,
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

    page =
      Enum.map(items, fn item ->
        item |> Map.delete(:reason) |> Map.put(:public_reason, public_reason(item))
      end)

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

  def request(jids, id, reason, context \\ nil)

  def request(jids, id, reason, context) when is_binary(reason) and byte_size(reason) <= 4000 do
    reason = String.trim(reason)
    context = if context != "", do: context

    with {:ok, id} <- parse_id(id),
         true <- is_nil(context) or ReviewFeedback.valid_context?(context),
         true <- String.valid?(reason) and String.length(reason) in 1..1000,
         false <- AIInput.unsafe_controls?(reason) do
      transact(fn ->
        now = DateTime.utc_now(:second)

        query =
          from i in owned(jids),
            where: i.id == ^id and is_nil(i.voided_at) and is_nil(i.appealed_at)

        if Repo.exists?(query) do
          Repo.insert!(%Appeal{
            infringement_id: id,
            request: reason,
            context: context,
            inserted_at: now
          })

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

  def request(_, _, _, _), do: {:error, :invalid}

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
        select_merge: %{appeal: a.request, appeal_context: a.context},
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
