defmodule DevsnorteAdminBotWeb.Throttle do
  use GenServer
  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  def allow?(conn) do
    ip = conn.remote_ip |> :inet.ntoa() |> to_string()

    source =
      if ip == Application.get_env(:devsnorte_admin_bot, :trusted_proxy),
        do: List.first(Plug.Conn.get_req_header(conn, "cf-connecting-ip")) || ip,
        else: ip

    GenServer.call(__MODULE__, {:check, source})
  end

  @impl true
  def init(_), do: {:ok, {div(System.monotonic_time(:second), 60), %{}}}
  @impl true
  def handle_call({:check, key}, _, {previous, counts}) do
    minute = div(System.monotonic_time(:second), 60)
    counts = if previous == minute, do: counts, else: %{}
    n = Map.get(counts, key, 0)

    if n >= 10 or (n == 0 and map_size(counts) >= 20_000),
      do: {:reply, false, {minute, counts}},
      else: {:reply, true, {minute, Map.put(counts, key, n + 1)}}
  end
end
