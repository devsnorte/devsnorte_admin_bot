defmodule DevsnorteAdminBotWeb.Router do
  use DevsnorteAdminBotWeb, :router

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/api", DevsnorteAdminBotWeb do
    pipe_through :api
  end
end
