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

  defp text_message(now, seconds, overrides \\ %{}) do
    sticker(now, seconds, Map.merge(%{"kind" => "text", "text" => "oi"}, overrides))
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
      assert Jason.decode!(raw)["text"] =~ "duas figurinhas seguidas"
      Req.Test.json(conn, %{"ok" => true})
    end)

    assert :ok = perform_job(ActionWorker, %{action_id: warning.id})
    delivered = Repo.reload!(warning).updated_at
    for t <- [1, 2, 3, 100, 200, 300], do: sticker(delivered, t)
    text_message(delivered, 301, %{"sender_jid" => "other@lid"})
    for t <- [302, 303, 304], do: sticker(delivered, t)
    refute Repo.get_by(Action, kind: :remove_member)
    text_message(delivered, 305)
    sticker(delivered, 306)
    sticker(delivered, 307)
    refute Repo.get_by(Action, kind: :remove_member)
    sticker(delivered, 308)
    sticker(delivered, 309)
    assert Repo.get_by!(Action, kind: :remove_member).status == :pending
    assert Repo.all(Infringement) == []
  end

  test "gaps under ten minutes, other people and other groups do not break the sequence", %{
    now: now
  } do
    sticker(now, -1198)
    text_message(now, -600, %{"sender_jid" => "other@lid"})
    sticker(now, -599)
    text_message(now, -1, %{"group_jid" => "other@g.us"})
    third = sticker(now, 0)
    assert Repo.get_by!(Action, kind: :warn_stickers).message_id == third["id"]
  end

  test "ten minutes since the last sticker starts a fresh sequence", %{now: now} do
    for t <- [-601, -600, 0, 1], do: sticker(now, t)
    assert Repo.all(Action) == []
    third = sticker(now, 2)
    assert Repo.get_by!(Action, kind: :warn_stickers).message_id == third["id"]
  end

  test "after delivery a new burst requires three stickers following a full pause", %{now: now} do
    for t <- [-2, -1, 0], do: sticker(now, t)
    Repo.update_all(Action, set: [status: :done, updated_at: now])
    for t <- [599, 600, 601, 1201, 1202], do: sticker(now, t)
    refute Repo.get_by(Action, kind: :remove_member)
    third = sticker(now, 1203)
    assert Repo.get_by!(Action, kind: :remove_member).message_id == third["id"]
  end

  test "pausing automatic bans keeps the warning and skips removal on repeat spam", %{now: now} do
    config = Application.fetch_env!(:devsnorte_admin_bot, :moderation)
    Application.put_env(:devsnorte_admin_bot, :moderation, Keyword.put(config, :auto_ban, false))
    for t <- [-2, -1, 0], do: sticker(now, t)
    assert [%Action{kind: :warn_stickers}] = Repo.all(Action)
    Repo.update_all(Action, set: [status: :done, updated_at: now])
    for t <- [600, 601, 602], do: sticker(now, t)
    assert [%Action{kind: :warn_stickers, status: :done}] = Repo.all(Action)
  end

  test "the sender's own other messages reset the count even within one second", %{now: now} do
    for kind <- ["text", "image", "other", "voice_note"] do
      sticker(now, 0)
      sticker(now, 0)
      sticker(now, 0, %{"kind" => kind})
    end

    assert Repo.all(Action) == []
    for _ <- 1..3, do: sticker(now, 0)
    assert [%Action{kind: :warn_stickers}] = Repo.all(Action)
  end

  test "admin and unknown roles cannot trigger a warning", %{now: now} do
    for role <- [nil, true] do
      text_message(now, 0)
      sticker(now, 0)
      sticker(now, 0)
      sticker(now, 0, %{"sender_is_admin" => role})
    end

    assert Repo.all(Action) == []
  end

  test "the 90 days start at successful delivery, not at the first burst", %{now: now} do
    day = 86_400
    for _ <- 1..3, do: sticker(now, -91 * day)
    delivered = DateTime.add(now, -89, :day)
    Repo.update_all(Action, set: [status: :done, updated_at: delivered])
    text_message(now, -1)
    for _ <- 1..3, do: sticker(now, 0)
    assert Repo.get_by!(Action, kind: :remove_member).status == :pending
  end

  test "a sequence that started before warning delivery cannot cause a removal", %{now: now} do
    for _ <- 1..3, do: sticker(now, -10)
    text_message(now, -5)
    sticker(now, -3)
    Repo.update_all(Action, set: [status: :done, updated_at: now])
    sticker(now, 1)
    sticker(now, 2)
    sticker(now, 3)
    refute Repo.get_by(Action, kind: :remove_member)
  end

  test "pending, expired or failed warnings never cause removal", %{now: now} do
    for offset <- [0, 100] do
      text_message(now, offset)
      for _ <- 1..3, do: sticker(now, offset)
    end

    assert [warning] = Repo.all(Action)
    Repo.update_all(Action, set: [status: :done, updated_at: DateTime.add(now, -91, :day)])
    text_message(now, 200)
    for _ <- 1..3, do: sticker(now, 200)
    assert Repo.aggregate(Action, :count) == 2
    Repo.update_all(from(a in Action, where: a.id != ^warning.id), set: [status: :failed])
    text_message(now, 300)
    for _ <- 1..3, do: sticker(now, 300)
    assert Repo.aggregate(Action, :count) == 3
    refute Repo.get_by(Action, kind: :remove_member)
  end
end
