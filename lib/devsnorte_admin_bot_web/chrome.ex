defmodule DevsnorteAdminBotWeb.Chrome do
  @moduledoc """
  `on_mount` hook for what every dashboard page shows in its shell: the pending-review count,
  the enforcement flag and the bridge health.

  No queries run in mount: the count loads in a `handle_params` hook and refreshes on each
  `{:moderation, :changed}` broadcast. Pages still handle that broadcast themselves for their
  own data (the hook returns `:cont`).
  """
  import Phoenix.Component, only: [assign: 2]
  import Phoenix.LiveView, only: [assign_async: 3, attach_hook: 4, connected?: 1]

  alias DevsnorteAdminBot.{Bridge, Moderation}

  def on_mount(:default, _params, _session, socket) do
    if connected?(socket), do: Moderation.subscribe()

    socket =
      socket
      |> assign(review_count: 0, enforcement: enforcement?())
      |> assign_async(:bridge, fn -> {:ok, %{bridge: Bridge.health()}} end)
      |> attach_hook(:review_count_params, :handle_params, fn _params, _uri, socket ->
        {:cont, refresh_count(socket)}
      end)
      |> attach_hook(:review_count_changes, :handle_info, fn
        {:moderation, :changed}, socket -> {:cont, refresh_count(socket)}
        _message, socket -> {:cont, socket}
      end)

    {:cont, socket}
  end

  defp refresh_count(socket), do: assign(socket, review_count: Moderation.review_count())

  defp enforcement? do
    Application.fetch_env!(:devsnorte_admin_bot, :moderation)[:enforcement] == true
  end
end
