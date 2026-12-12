defmodule DevsnorteAdminBot.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      DevsnorteAdminBotWeb.Telemetry,
      DevsnorteAdminBotWeb.Throttle,
      DevsnorteAdminBot.Repo,
      {Ecto.Migrator,
       repos: Application.fetch_env!(:devsnorte_admin_bot, :ecto_repos), skip: skip_migrations?()},
      # Before Oban: jobs broadcast on this PubSub as soon as Oban starts running them.
      {Phoenix.PubSub, name: DevsnorteAdminBot.PubSub},
      {Oban, Application.fetch_env!(:devsnorte_admin_bot, Oban)},
      {DNSCluster,
       query: Application.get_env(:devsnorte_admin_bot, :dns_cluster_query) || :ignore},
      # Start a worker by calling: DevsnorteAdminBot.Worker.start_link(arg)
      # {DevsnorteAdminBot.Worker, arg},
      # Start to serve requests, typically the last entry
      DevsnorteAdminBotWeb.Endpoint
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: DevsnorteAdminBot.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    DevsnorteAdminBotWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  defp skip_migrations?() do
    # By default, sqlite migrations are run when using a release
    System.get_env("RELEASE_NAME") == nil
  end
end
