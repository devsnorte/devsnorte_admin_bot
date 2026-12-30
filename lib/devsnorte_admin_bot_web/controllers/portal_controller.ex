defmodule DevsnorteAdminBotWeb.PortalController do
  use DevsnorteAdminBotWeb, :controller
  alias DevsnorteAdminBot.{Moderation, Portal, Privacy.Retention, Rankings}
  alias DevsnorteAdminBot.Identity.Membership
  alias DevsnorteAdminBot.Moderation.Policy

  plug :no_store
  plug :limit when action in [:login, :appeal]

  defp limit(conn, _) do
    if DevsnorteAdminBotWeb.Throttle.allow?(conn),
      do: conn,
      else:
        conn
        |> put_resp_header("retry-after", "60")
        |> send_resp(429, "Muitas tentativas. Aguarde um minuto.")
        |> halt()
  end

  defp no_store(conn, _),
    do:
      conn
      |> put_resp_header("cache-control", "private, no-store")
      |> put_resp_header("referrer-policy", "no-referrer")
      |> put_resp_header(
        "content-security-policy",
        "default-src 'none'; style-src 'self'; font-src 'self'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'"
      )

  def index(conn, params) do
    jids = Portal.identities(get_session(conn, :portal_token))

    {items, cursor} =
      if jids == [],
        do: {nil, nil},
        else: DevsnorteAdminBot.Appeals.history(jids, params["antes"])

    render(conn, :index,
      cursor: cursor,
      page_title: "Minhas infrações",
      portal: true,
      items: items
    )
  end

  def ranking(conn, _) do
    group = Policy.live_group_jid()
    jids = Portal.identities(get_session(conn, :portal_token))

    cond do
      jids == [] ->
        ranking_entry(conn, false)

      not Membership.member?(jids, group) ->
        conn |> put_status(:forbidden) |> ranking_entry(true)

      true ->
        now = DateTime.utc_now(:second)

        render(conn, :ranking,
          portal: true,
          page_title: "Ranking",
          group: group,
          start: Rankings.week_start(now),
          weekly: group |> Rankings.top(now) |> Rankings.for_members(),
          all_time: group |> Rankings.all_time(now) |> Rankings.for_members()
        )
    end
  end

  defp ranking_entry(conn, signed_in),
    do: render(conn, :ranking_entry, portal: true, page_title: "Ranking", signed_in: signed_in)

  def privacy(conn, _) do
    provider = Application.fetch_env!(:devsnorte_admin_bot, :judge)[:provider]

    render(conn, :privacy,
      page_title: "Privacidade no Devs Norte",
      portal: true,
      periods: Retention.periods(),
      retention_enabled: Retention.enabled?(),
      judge: if(provider == :anthropic, do: "Anthropic", else: "OpenAI")
    )
  end

  def login(conn, params) do
    path = page_path(params)

    case Portal.redeem(params["portal_code"]) do
      {:ok, token} ->
        Portal.logout(get_session(conn, :portal_token))

        conn
        |> configure_session(renew: true)
        |> put_session(:portal_token, token)
        |> redirect(to: path)

      :error ->
        back(conn, :error, "Código inválido ou expirado. Peça outro no WhatsApp.", path)
    end
  end

  def logout(conn, params) do
    token = get_session(conn, :portal_token)
    if conn.body_params["all"] == "true", do: Portal.logout_all(token), else: Portal.logout(token)
    conn |> delete_session(:portal_token) |> redirect(to: page_path(params))
  end

  def appeal(conn, %{"id" => id} = params) do
    case Portal.identities(get_session(conn, :portal_token)) do
      [] ->
        back(conn, :error, "Sua sessão expirou. Peça outro código.")

      jids ->
        case Moderation.request_review(jids, id, params["appeal"], params["appeal_context"]) do
          :ok -> back(conn, :info, "Pedido enviado aos admins. Consulte o resultado aqui.")
          {:error, :invalid} -> back(conn, :error, "Explique seu pedido em até 1.000 caracteres.")
          _ -> back(conn, :error, "Esta infração não está disponível para revisão.")
        end
    end
  end

  # A fixed choice, so a submitted value can never become the redirect target.
  defp page_path(%{"page" => "ranking"}), do: ~p"/placar"
  defp page_path(_), do: ~p"/infracoes"

  defp back(conn, kind, message, path \\ ~p"/infracoes"),
    do: conn |> put_flash(kind, message) |> redirect(to: path)
end
