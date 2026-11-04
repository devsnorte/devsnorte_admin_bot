defmodule DevsnorteAdminBotWeb.HomeLive do
  use DevsnorteAdminBotWeb, :live_view

  @impl true
  def mount(_params, _session, socket), do: {:ok, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <main class="container">
      <h1>Devs Norte · Moderação</h1>
      <p class="muted">{@admin_email}</p>
    </main>
    """
  end
end
