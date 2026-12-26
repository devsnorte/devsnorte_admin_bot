defmodule DevsnorteAdminBotWeb.Router do
  use DevsnorteAdminBotWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {DevsnorteAdminBotWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :admin do
    plug DevsnorteAdminBotWeb.AccessAuth
  end

  # Image blobs for the dashboard. Not the :browser pipeline: <img> requests send
  # `Accept: image/*`, which `accepts ["html"]` would reject. Same AccessAuth gate.
  pipeline :admin_media do
    plug :fetch_session
    plug DevsnorteAdminBotWeb.AccessAuth
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", DevsnorteAdminBotWeb do
    pipe_through :browser

    get "/infracoes", PortalController, :index
    get "/infracoes/privacidade", PortalController, :privacy
    get "/infracoes/ranking", PortalController, :ranking
    post "/infracoes/entrar", PortalController, :login
    post "/infracoes/sair", PortalController, :logout
    post "/infracoes/:id/revisao", PortalController, :appeal
  end

  scope "/", DevsnorteAdminBotWeb do
    pipe_through [:browser, :admin]

    live_session :admin,
      on_mount: [{DevsnorteAdminBotWeb.AccessAuth, :admin}, DevsnorteAdminBotWeb.Chrome] do
      live "/", MembersLive
      live "/members/:id", MemberLive
      live "/review", ReviewLive
      live "/operations", OperationsLive
      live "/activity", ActivityLive
      live "/ranking", RankingLive
    end
  end

  scope "/", DevsnorteAdminBotWeb do
    pipe_through :admin_media

    get "/media/:message_id/:position", MediaController, :show
  end

  scope "/api", DevsnorteAdminBotWeb do
    pipe_through :api
  end
end
