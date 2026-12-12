defmodule DevsnorteAdminBotWeb.PortalController do
  use DevsnorteAdminBotWeb, :controller
  alias DevsnorteAdminBot.{Moderation, Portal}

  plug :no_store
  defp no_store(conn, _), do: put_resp_header(conn, "cache-control", "private, no-store")

  def index(conn, _) do
    jids = Portal.identities(get_session(conn, :portal_token))
    phone = Application.get_env(:devsnorte_admin_bot, :bot_phone, "")
    whatsapp = if phone =~ ~r/\A[0-9]{8,15}\z/, do: "https://wa.me/#{phone}?text=%2Finfracoes"

    render(conn, :index,
      page_title: "Minhas infrações",
      portal: true,
      whatsapp: whatsapp,
      items: if(jids != [], do: Moderation.member_history(jids))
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
    Portal.logout(get_session(conn, :portal_token))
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
