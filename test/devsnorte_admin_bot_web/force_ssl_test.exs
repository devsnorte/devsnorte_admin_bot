defmodule DevsnorteAdminBotWeb.ForceSslTest do
  use ExUnit.Case, async: true

  import Plug.Test

  # The exact options the production endpoint compiles Plug.SSL with.
  defp prod_ssl_opts do
    "../../config/prod.exs"
    |> Path.expand(__DIR__)
    |> Config.Reader.read!()
    |> get_in([:devsnorte_admin_bot, DevsnorteAdminBotWeb.Endpoint, :force_ssl])
    |> Plug.SSL.init()
  end

  defp call(method, host, path) do
    conn(method, "http://#{host}#{path}") |> Plug.SSL.call(prod_ssl_opts())
  end

  test "bridge delivery over plain http on the compose network is not redirected" do
    conn = call(:post, "app", "/bridge/messages")
    refute conn.halted
    assert conn.status == nil
  end

  test "the container healthcheck is not redirected" do
    refute call(:get, "app", "/healthz").halted
  end

  test "any other plain-http request is redirected to https" do
    conn = call(:get, "app", "/members")
    assert conn.halted
    assert conn.status in [301, 307]
    assert ["https://app/members"] = Plug.Conn.get_resp_header(conn, "location")
  end

  test "only the exact bridge path is exempt" do
    assert call(:post, "app", "/bridge/messages/extra").halted
  end
end
