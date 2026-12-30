defmodule DevsnorteAdminBot.Moderation.ActionWorkerTest do
  use DevsnorteAdminBot.DataCase, async: false

  alias DevsnorteAdminBot.Moderation
  alias DevsnorteAdminBot.Moderation.{Action, ActionWorker, Infringement, Member, Message}
  alias DevsnorteAdminBot.Signature

  @secret "bridge_test_secret"

  setup do
    original = Application.fetch_env!(:devsnorte_admin_bot, :moderation)

    on_exit(fn -> Application.put_env(:devsnorte_admin_bot, :moderation, original) end)

    Phoenix.PubSub.subscribe(DevsnorteAdminBot.PubSub, "moderation")

    member =
      Repo.insert!(%Member{jid: "123456@lid", phone: "5591999999999", name: "Fulano"})

    Repo.insert!(%Message{
      id: "MSG1",
      group_jid: "120363@g.us",
      member_id: member.id,
      kind: :text,
      text: "x",
      sent_at: DateTime.utc_now(:second)
    })

    {:ok, member: member}
  end

  defp enforcement(value) do
    config = Application.fetch_env!(:devsnorte_admin_bot, :moderation)

    Application.put_env(
      :devsnorte_admin_bot,
      :moderation,
      Keyword.put(config, :enforcement, value)
    )
  end

  defp action(member, kind, attrs \\ []) do
    Repo.insert!(
      struct!(
        %Action{
          kind: kind,
          group_jid: "120363@g.us",
          member_id: member.id,
          message_id: "MSG1",
          created_by: "bot"
        },
        attrs
      )
    )
  end

  defp run(action, opts \\ []), do: perform_job(ActionWorker, %{action_id: action.id}, opts)

  defp stub_bridge_flunk do
    Req.Test.stub(DevsnorteAdminBot.Bridge, fn _conn -> flunk("bridge must not be called") end)
  end

  # Replies 200 and reports the request, after checking its signature.
  defp stub_bridge_ok do
    test_pid = self()

    Req.Test.stub(DevsnorteAdminBot.Bridge, fn conn ->
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      [ts] = Plug.Conn.get_req_header(conn, "x-bridge-timestamp")
      [sig] = Plug.Conn.get_req_header(conn, "x-bridge-signature")
      assert Signature.valid?(@secret, ts, raw, sig)
      send(test_pid, {:bridge, conn.method, conn.request_path, Jason.decode!(raw)})
      Req.Test.json(conn, %{"ok" => true})
    end)
  end

  defp stub_bridge_500 do
    Req.Test.stub(DevsnorteAdminBot.Bridge, fn conn ->
      conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{"error" => "boom"})
    end)
  end

  test "revoke uses the original sender when the member has another identity", %{member: member} do
    enforcement(true)
    stub_bridge_ok()

    Repo.get!(Message, "MSG1")
    |> Ecto.Changeset.change(sender_jid: "123@s.whatsapp.net")
    |> Repo.update!()

    assert :ok = run(action(member, :delete_message))
    assert_receive {:bridge, "POST", "/actions/delete", %{"sender_jid" => "123@s.whatsapp.net"}}
  end

  test "group rules enforce removals only in Devs Norte", %{member: member} do
    enforcement(:group_rules)
    stub_bridge_ok()
    outside = action(member, :remove_member, group_jid: "outside@g.us")
    assert :ok = run(outside)
    assert Repo.reload!(outside).status == :skipped
    refute_received {:bridge, _, _, _}
    assert :ok = run(action(member, :remove_member))
    assert_receive {:bridge, "POST", "/actions/remove", %{"group_jid" => "120363@g.us"}}
  end

  describe "automatic removals paused" do
    setup do
      config = Application.fetch_env!(:devsnorte_admin_bot, :moderation)

      Application.put_env(
        :devsnorte_admin_bot,
        :moderation,
        Keyword.merge(config, enforcement: :group_rules, auto_ban: false)
      )
    end

    test "betting and crossing the strike limit still record strikes and delete messages", %{
      member: member
    } do
      stub_bridge_ok()

      for {category, index} <- Enum.with_index(["bet", "conduct", "conduct", "conduct"]) do
        msg = DevsnorteAdminBot.ModerationFixtures.message(member)

        verdict = %{
          "category" => category,
          "standalone_violation" => true,
          "confidence" => 100,
          "violation" => true,
          "reason_pt" =>
            if(category == "bet",
              do: "Promove apostas com bônus sem depósito.",
              else: "Ataque pessoal direto."
            )
        }

        assert {:ok, :strike} = Moderation.apply_verdict(msg, nil, verdict, "bot")
        assert Repo.aggregate(Infringement, :count) == index + 1
        assert :ok = run(Repo.get_by!(Action, kind: :delete_message, message_id: msg.id))
        assert_receive {:bridge, "POST", "/actions/delete", _}
      end

      assert Repo.get_by!(Action, kind: :warn_member)
      refute Repo.get_by(Action, kind: :remove_member)
    end

    test "skips previously queued automatic removals but honors a manual ban", %{member: member} do
      stub_bridge_flunk()

      strike =
        DevsnorteAdminBot.ModerationFixtures.infringement(member, %{
          message_id: "MSG1",
          category: :bet
        })

      for removal <- [
            action(member, :remove_member, source: :verdict, infringement_id: strike.id),
            action(member, :remove_member, source: :stickers)
          ] do
        assert :ok = run(removal)
        assert Repo.reload!(removal).status == :skipped
      end

      assert Repo.reload!(member).status == :active
      stub_bridge_ok()
      assert {:ok, manual} = Moderation.ban_member(member.id, "admin@x")
      assert :ok = run(manual)
      assert_receive {:bridge, "POST", "/actions/remove", _}
    end
  end

  test "enforcement off marks the action skipped without any HTTP", %{member: member} do
    enforcement(false)
    stub_bridge_flunk()
    action = action(member, :delete_message)

    assert :ok = run(action)
    assert Repo.reload!(action).status == :skipped
    assert_receive {:moderation, :changed}
  end

  test "sound-sticker enforcement sends only the sticker deletion", %{member: member} do
    enforcement(:sound_stickers)
    stub_bridge_flunk()
    other = action(member, :delete_message)
    assert :ok = run(other)
    assert Repo.reload!(other).status == :skipped

    Repo.get!(Message, "MSG1") |> Ecto.Changeset.change(kind: :sound_sticker) |> Repo.update!()
    removal = action(member, :remove_member)
    assert :ok = run(removal)
    assert Repo.reload!(removal).status == :skipped

    other_group = "observation@g.us"

    Repo.insert!(%Message{
      id: "OBS",
      group_jid: other_group,
      kind: :sound_sticker,
      member_id: member.id,
      sent_at: DateTime.utc_now(:second)
    })

    observed = action(member, :delete_message, group_jid: other_group, message_id: "OBS")
    assert :ok = run(observed)
    assert Repo.reload!(observed).status == :skipped

    stub_bridge_ok()
    sticker = action(member, :delete_message)
    assert :ok = run(sticker)
    assert Repo.reload!(sticker).status == :done
    assert_receive {:bridge, "POST", "/actions/delete", %{"message_id" => "MSG1"}}
  end

  test "group_media sends a voice-note deletion only for the configured group", %{member: member} do
    Repo.get!(Message, "MSG1") |> Ecto.Changeset.change(kind: :voice_note) |> Repo.update!()
    stub_bridge_flunk()
    enforcement(:sound_stickers)
    disabled = action(member, :delete_message)
    assert :ok = run(disabled)
    assert Repo.reload!(disabled).status == :skipped

    enforcement(:group_media)
    outside = action(member, :delete_message, group_jid: "other@g.us")
    assert :ok = run(outside)
    assert Repo.reload!(outside).status == :skipped

    stub_bridge_ok()
    live = action(member, :delete_message)
    assert :ok = run(live)

    assert_receive {:bridge, "POST", "/actions/delete",
                    %{"message_id" => "MSG1", "group_jid" => "120363@g.us"}}

    assert Repo.reload!(live).status == :done
  end

  test "an action that is not pending is left alone", %{member: member} do
    enforcement(true)
    stub_bridge_flunk()
    action = action(member, :delete_message, status: :done)

    assert :ok = run(action)
    assert Repo.reload!(action).status == :done
  end

  test "delete success posts a signed request and marks done", %{member: member} do
    enforcement(true)
    stub_bridge_ok()
    action = action(member, :delete_message)

    assert :ok = run(action)
    assert Repo.reload!(action).status == :done

    assert_receive {:bridge, "POST", "/actions/delete",
                    %{
                      "group_jid" => "120363@g.us",
                      "sender_jid" => "123456@lid",
                      "message_id" => "MSG1"
                    }}

    assert_receive {:moderation, :changed}
  end

  test "remove success marks the action done and the member removed", %{member: member} do
    enforcement(true)
    stub_bridge_ok()
    action = action(member, :remove_member)

    assert :ok = run(action)
    assert Repo.reload!(action).status == :done
    assert_receive {:bridge, "POST", "/actions/remove", %{"jid" => "123456@lid"} = body}
    assert body["group_jid"] == "120363@g.us"

    member = Repo.reload!(member)
    assert member.status == :removed
    assert %DateTime{} = member.removed_at
  end

  test "bridge 500 on the first attempt errors and stays pending", %{member: member} do
    enforcement(true)
    stub_bridge_500()
    action = action(member, :remove_member)

    assert {:error, _} = run(action)
    assert Repo.reload!(action).status == :pending
    assert Repo.reload!(member).status == :active
  end

  test "bridge 500 on the final attempt marks the action failed", %{member: member} do
    enforcement(true)
    stub_bridge_500()
    action = action(member, :remove_member)

    assert :ok = run(action, attempt: 5)
    failed = Repo.reload!(action)
    assert failed.status == :failed
    assert failed.error =~ "500"
    assert Repo.reload!(member).status == :active
  end
end
