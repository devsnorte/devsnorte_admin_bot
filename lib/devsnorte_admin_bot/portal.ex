defmodule DevsnorteAdminBot.Portal do
  @moduledoc "Short-lived credentials issued by the signed WhatsApp bridge."
  import Ecto.Query
  alias DevsnorteAdminBot.Repo

  @jid ~r/\A[0-9]+@(lid|s\.whatsapp\.net)\z/

  def register(%{"code_hash" => hash, "jid" => jid} = attrs)
      when is_binary(hash) and is_binary(jid) do
    alt = attrs["alternate"]
    now = System.system_time(:second)

    if hash =~ ~r/\A[0-9a-f]{64}\z/ and jid =~ @jid and
         (is_nil(alt) or (is_binary(alt) and alt =~ @jid)) do
      ids = Enum.reject([jid, alt], &is_nil/1)

      Repo.transaction(
        fn ->
          Repo.delete_all(
            from g in "portal_grants",
              where:
                g.expires_at <= ^now or
                  (is_nil(g.session_hash) and (g.jid in ^ids or g.alternate in ^ids))
          )

          Repo.insert_all(
            "portal_grants",
            [%{code_hash: hash, jid: jid, alternate: alt, expires_at: now + 300}],
            on_conflict: :nothing
          )

          :registered
        end,
        mode: :immediate
      )
    else
      :error
    end
  end

  def register(_), do: :error

  def redeem(code) when is_binary(code) and byte_size(code) <= 64 do
    hash = digest(code |> String.trim() |> String.upcase())
    now = System.system_time(:second)
    token = Base.url_encode64(:crypto.strong_rand_bytes(32))

    query =
      from g in "portal_grants",
        where: g.code_hash == ^hash and is_nil(g.session_hash) and g.expires_at > ^now

    case Repo.update_all(query, set: [session_hash: digest(token), expires_at: now + 1800]) do
      {1, _} -> {:ok, token}
      _ -> :error
    end
  end

  def redeem(_), do: :error

  def identities(token) when is_binary(token) do
    now = System.system_time(:second)

    case Repo.one(
           from g in "portal_grants",
             where: g.session_hash == ^digest(token) and g.expires_at > ^now,
             select: [g.jid, g.alternate]
         ) do
      nil -> []
      ids -> Enum.reject(ids, &is_nil/1)
    end
  end

  def identities(_), do: []

  def logout(token) when is_binary(token) do
    Repo.delete_all(from g in "portal_grants", where: g.session_hash == ^digest(token))
  end

  def logout(_), do: :ok

  def logout_all(token) do
    ids = identities(token)
    Repo.delete_all(from g in "portal_grants", where: g.jid in ^ids or g.alternate in ^ids)
  end

  defp digest(value), do: Base.encode16(:crypto.hash(:sha256, value), case: :lower)
end
