defmodule DevsnorteAdminBotWeb.MembersLive do
  use DevsnorteAdminBotWeb, :live_view

  alias DevsnorteAdminBot.Moderation

  @impl true
  def mount(_params, _session, socket),
    do: {:ok, assign(socket, page_title: "Membros", members: [], filtered: [], query: "")}

  @impl true
  def handle_params(_params, _uri, socket), do: {:noreply, load(socket)}

  @impl true
  def handle_info({:moderation, :changed}, socket), do: {:noreply, load(socket)}

  @impl true
  def handle_event("search", %{"q" => query}, socket), do: {:noreply, filter(socket, query)}

  defp load(socket) do
    socket |> assign(:members, Moderation.list_members()) |> filter(socket.assigns.query)
  end

  defp filter(socket, ""), do: assign(socket, query: "", filtered: socket.assigns.members)

  defp filter(socket, query) do
    needle = normalize(query)
    phone = String.replace(query, ~r/[^0-9]/, "")
    phone_query? = phone != "" and String.match?(query, ~r/^[0-9()+. -]+$/)

    matches =
      Enum.filter(socket.assigns.members, fn member ->
        String.contains?(normalize(member_name(member)), needle) or
          (phone_query? and
             String.contains?(String.replace(member.phone || "", ~r/[^0-9]/, ""), phone))
      end)

    assign(socket, query: query, filtered: matches)
  end

  defp normalize(value),
    do:
      value
      |> String.trim()
      |> String.downcase()
      |> String.normalize(:nfd)
      |> String.replace(~r/\p{Mn}/u, "")

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      section={:members}
      admin_email={@admin_email}
      review_count={@review_count}
      enforcement={@enforcement}
      bridge={@bridge}
    >
      <.page_heading title="Membros" count={length(@filtered)} />
      <form
        :if={@members != []}
        id="member-search"
        class="search"
        role="search"
        phx-change="search"
        phx-submit="search"
      >
        <label for="member-query" class="sr-only">Buscar membro por nome ou telefone</label>
        <.icon name="search" />
        <input
          type="search"
          id="member-query"
          name="q"
          value={@query}
          placeholder="Buscar por nome ou telefone"
          phx-debounce="150"
          autocomplete="off"
        />
      </form>
      <p :if={@members == []} class="empty">Nenhum membro ainda.</p>
      <p :if={@members != [] && @filtered == []} class="empty" role="status">
        Nenhum membro encontrado.
      </p>
      <ul :if={@filtered != []} class="directory" aria-label="Lista de membros">
        <li :for={member <- @filtered} id={"member-#{member.id}"}>
          <.link navigate={~p"/members/#{member.id}"} class="directory-link">
            <.avatar name={member_name(member)} />
            <span class="identity">
              <strong>{member_name(member)}</strong>
              <span :if={member.phone != member_name(member)} class="muted">
                {member.phone || "Sem telefone"}
              </span>
            </span>
            <span class="strike-line">
              <strong>{member.active_strikes}</strong>
              {if member.active_strikes == 1, do: "strike ativo", else: "strikes ativos"}
              <span class="divider">·</span> {member.total_strikes} no total
            </span>
            <.status_badge status={member.status} />
            <.icon name="next" />
          </.link>
        </li>
      </ul>
    </Layouts.app>
    """
  end
end
