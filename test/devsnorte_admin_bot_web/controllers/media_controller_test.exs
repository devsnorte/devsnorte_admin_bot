defmodule DevsnorteAdminBotWeb.MediaControllerTest do
  use DevsnorteAdminBotWeb.ConnCase, async: false

  import DevsnorteAdminBot.ModerationFixtures

  @png <<137, 80, 78, 71, 13, 10, 26, 10>>

  test "serves the image with its type, private cache and nosniff", %{conn: conn} do
    msg = member() |> message() |> media([{"image/jpeg", "jpg"}, {"image/png", @png}])

    first = conn |> put_req_header("accept", "image/avif,image/*") |> get(~p"/media/#{msg.id}/0")
    assert response(first, 200) == "jpg"
    assert get_resp_header(first, "content-type") == ["image/jpeg"]
    assert get_resp_header(first, "cache-control") == ["private, no-store"]
    assert get_resp_header(first, "x-content-type-options") == ["nosniff"]

    second = get(build_conn(), ~p"/media/#{msg.id}/1")
    assert response(second, 200) == @png
    assert get_resp_header(second, "content-type") == ["image/png"]
  end

  test "404 for no media, an unknown position, a bad position or an unknown message", %{
    conn: conn
  } do
    plain = member() |> message()
    with_media = member() |> message() |> media()

    for path <- [
          ~p"/media/#{plain.id}/0",
          ~p"/media/#{with_media.id}/5",
          ~p"/media/#{with_media.id}/abc",
          ~p"/media/#{with_media.id}/0x",
          ~p"/media/nope/0"
        ] do
      assert get(conn, path).status == 404, path
    end
  end

  describe "access control" do
    setup do
      original = Application.get_env(:devsnorte_admin_bot, :access)

      Application.put_env(:devsnorte_admin_bot, :access,
        mode: :cloudflare,
        team_domain: "t.example",
        aud: "x"
      )

      on_exit(fn -> Application.put_env(:devsnorte_admin_bot, :access, original) end)
    end

    test "without a Cloudflare Access JWT the image is forbidden", %{conn: conn} do
      msg = member() |> message() |> media()
      assert get(conn, ~p"/media/#{msg.id}/0").status == 403
    end
  end
end
