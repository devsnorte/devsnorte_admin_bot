defmodule DevsnorteAdminBotWeb.MediaController do
  @moduledoc "Serves a message's stored image to dashboard admins (route behind `AccessAuth`)."
  use DevsnorteAdminBotWeb, :controller

  alias DevsnorteAdminBot.Moderation

  def show(conn, %{"message_id" => message_id, "position" => position}) do
    with true <- DevsnorteAdminBot.Roles.allowed?(conn.assigns.admin_email, :review),
         {pos, ""} <- Integer.parse(position),
         {mime, data} <- Moderation.get_media(message_id, pos) do
      conn
      |> put_resp_content_type(mime, nil)
      |> put_resp_header("cache-control", "private, no-store")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> send_resp(200, data)
    else
      _missing -> send_resp(conn, 404, "")
    end
  end
end
