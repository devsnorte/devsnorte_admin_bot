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
    phone = Application.get_env(:devsnorte_admin_bot, :bot_phone, "")
    whatsapp = if phone =~ ~r/\A[0-9]{8,15}\z/, do: "https://wa.me/#{phone}?text=%2Finfracoes"

    {items, cursor} =
      if jids == [],
        do: {nil, nil},
        else: DevsnorteAdminBot.Appeals.history(jids, params["antes"])

    render(conn, :index,
      cursor: cursor,
      page_title: "Minhas infrações",
      portal: true,
      whatsapp: whatsapp,
      items: items
    )
  end

  def ranking(conn, _) do
    group = Policy.live_group_jid()
    jids = Portal.identities(get_session(conn, :portal_token))

    cond do
      jids == [] ->
        back(conn, :info, "Entre com seu código para ver o ranking.")

      not Membership.member?(jids, group) ->
        back(
          conn,
          :error,
          "O ranking é só para participantes do Devs Norte. Se você está no grupo, envie uma mensagem lá e tente de novo."
        )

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
    case Portal.redeem(params["portal_code"]) do
      {:ok, token} ->
        Portal.logout(get_session(conn, :portal_token))

        conn
        |> configure_session(renew: true)
        |> put_session(:portal_token, token)
        |> redirect(to: ~p"/infracoes")

      :error ->
        back(conn, :error, "Código inválido ou expirado. Peça outro no WhatsApp.")
    end
  end

  def logout(conn, _) do
    token = get_session(conn, :portal_token)
    if conn.body_params["all"] == "true", do: Portal.logout_all(token), else: Portal.logout(token)
    conn |> delete_session(:portal_token) |> redirect(to: ~p"/infracoes")
  end

  def appeal(conn, %{"id" => id} = params) do
    case Portal.identities(get_session(conn, :portal_token)) do
      [] ->
        back(conn, :error, "Sua sessão expirou. Peça outro código.")

      jids ->
        case Moderation.request_review(jids, id, params["appeal"]) do
          :ok -> back(conn, :info, "Pedido enviado aos admins. Consulte o resultado aqui.")
          {:error, :invalid} -> back(conn, :error, "Explique seu pedido em até 1.000 caracteres.")
          _ -> back(conn, :error, "Esta infração não está disponível para revisão.")
        end
    end
  end

  defp back(conn, kind, message),
    do: conn |> put_flash(kind, message) |> redirect(to: ~p"/infracoes")
end
