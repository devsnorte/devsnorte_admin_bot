defmodule DevsnorteAdminBot.Moderation.StickerSpamTest do
  use DevsnorteAdminBot.DataCase, async: false
  alias DevsnorteAdminBot.{Bridge, Moderation}
  alias DevsnorteAdminBot.Moderation.{Action, ActionWorker, Infringement}

  setup do
    previous = Application.fetch_env!(:devsnorte_admin_bot, :moderation)

    Application.put_env(
      :devsnorte_admin_bot,
      :moderation,
      Keyword.put(previous, :enforcement, :group_rules)
    )

    on_exit(fn -> Application.put_env(:devsnorte_admin_bot, :moderation, previous) end)
    %{now: DateTime.utc_now(:second)}
  end

  defp sticker(now, seconds, overrides \\ %{}) do
    attrs =
      Map.merge(
        %{
          "id" => "S#{System.unique_integer([:positive])}",
          "kind" => "sticker",
          "sender_jid" => "123@lid",
          "sender_is_admin" => false,
          "group_jid" => "120363@g.us",
          "sent_at" => DateTime.add(now, seconds) |> DateTime.to_iso8601()
        },
        overrides
      )

    assert {:ok, :new} = Moderation.ingest(attrs)
    attrs
  end

  test "two allowed, a single private warning, then removal only for a new burst", %{now: now} do
    sticker(now, -2)
    sticker(now, -1)
    assert Repo.all(Action) == []
    third = sticker(now, 0)
    assert {:ok, :duplicate} = Moderation.ingest(third)
    sticker(now, 0)
    assert [%Action{kind: :warn_stickers} = warning] = Repo.all(Action)
    assert Repo.all(Infringement) == []

    Req.Test.stub(Bridge, fn conn ->
      assert conn.request_path == "/actions/warn"
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      assert Jason.decode!(raw)["text"] =~ "duas figurinhas"
      Req.Test.json(conn, %{"ok" => true})
    end)

    assert :ok = perform_job(ActionWorker, %{action_id: warning.id})
    delivered = Repo.reload!(warning).updated_at
    for t <- [1, 2, 3, 40, 70, 71, 72, 140, 141], do: sticker(delivered, t)
    refute Repo.get_by(Action, kind: :remove_member)
    sticker(delivered, 142)
    sticker(delivered, 143)
    assert Repo.get_by!(Action, kind: :remove_member).status == :pending
    assert Repo.all(Infringement) == []
  end

  test "separates senders, groups, roles and old stickers", %{now: now} do
    sticker(now, -60)
    sticker(now, -2)
    sticker(now, -1, %{"sender_jid" => "other@lid"})
    sticker(now, -1, %{"group_jid" => "other@g.us"})
    sticker(now, -1, %{"sender_is_admin" => true})
    sticker(now, -1, %{"sender_is_admin" => nil})
    sticker(now, 0)
    assert Repo.all(Action) == []
  end

  test "pending, expired or failed warnings never cause removal", %{now: now} do
    for offset <- [0, 100], _ <- 1..3, do: sticker(now, offset)
    assert [warning] = Repo.all(Action)
    Repo.update_all(Action, set: [status: :done, updated_at: DateTime.add(now, -91, :day)])
    for _ <- 1..3, do: sticker(now, 200)
    assert Repo.aggregate(Action, :count) == 2
    Repo.update_all(from(a in Action, where: a.id != ^warning.id), set: [status: :failed])
    for _ <- 1..3, do: sticker(now, 300)
    assert Repo.aggregate(Action, :count) == 3
    refute Repo.get_by(Action, kind: :remove_member)
  end
end
