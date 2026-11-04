defmodule DevsnorteAdminBotWeb.Router do
  use DevsnorteAdminBotWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {DevsnorteAdminBotWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug DevsnorteAdminBotWeb.AccessAuth
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", DevsnorteAdminBotWeb do
    pipe_through :browser

    live_session :admin,
      on_mount: [{DevsnorteAdminBotWeb.AccessAuth, :admin}, DevsnorteAdminBotWeb.Chrome] do
      live "/", MembersLive
      live "/members/:id", MemberLive
      live "/review", ReviewLive
      live "/activity", ActivityLive
    end
  end

  scope "/api", DevsnorteAdminBotWeb do
    pipe_through :api
  end
end
