defmodule DevsnorteAdminBot.Moderation.StrikeWarningsTest do
  use DevsnorteAdminBot.DataCase, async: false

  import DevsnorteAdminBot.ModerationFixtures
  alias DevsnorteAdminBot.{Bridge, Moderation}
  alias DevsnorteAdminBot.Moderation.{Action, ActionWorker, StrikeWarnings}

  @group "120363@g.us"

  setup do
    previous = Application.fetch_env!(:devsnorte_admin_bot, :moderation)

    Application.put_env(
      :devsnorte_admin_bot,
      :moderation,
      Keyword.merge(previous, enforcement: :group_media, live_group_jid: @group)
    )

    on_exit(fn -> Application.put_env(:devsnorte_admin_bot, :moderation, previous) end)
  end

  defp apply_strike(member, group \\ @group) do
    msg = message(member, %{group_jid: group, sender_is_admin: false, kind: :voice_note})

    verdict = %{
      "violation" => true,
      "category" => "voice_note",
      "standalone_violation" => true,
      "confidence" => 100,
      "reason_pt" => "Mensagem de voz"
    }

    assert {:ok, outcome} = Moderation.apply_verdict(msg, nil, verdict, "bot")
    assert outcome in [:strike, :strike_and_ban]
    msg
  end

  defp historical(member, opts \\ []) do
    msg = message(member, %{group_jid: opts[:group] || @group})
    infringement(member, Map.merge(%{message_id: msg.id}, Map.new(Keyword.drop(opts, [:group]))))
  end

  defp warnings, do: Repo.all(from a in Action, where: a.kind == :warn_member)
  defp catch_up, do: perform_job(StrikeWarnings, %{})
  defp deliver(action), do: perform_job(ActionWorker, %{action_id: action.id})

  test "a new second strike queues one private warning, including across catch-up and retries" do
    m = member()
    apply_strike(m)
    assert warnings() == []
    msg = apply_strike(m)
    assert :ok = catch_up()
    assert :ok = catch_up()
    assert [action] = warnings()
    assert action.member_id == m.id and action.message_id == msg.id
    assert_enqueued(worker: ActionWorker, args: %{action_id: action.id})

    test_pid = self()

    Req.Test.stub(Bridge, fn conn ->
      assert conn.request_path == "/actions/warn"
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      payload = Jason.decode!(body)
      assert payload["jid"] == m.jid and payload["group_jid"] == @group
      assert payload["message_id"] == msg.id
      assert payload["text"] =~ "2 infrações ativas nos últimos 90 dias"
      assert payload["text"] =~ "pode ser removido"
      send(test_pid, :warned)
      Req.Test.json(conn, %{"ok" => true})
    end)

    assert :ok = deliver(action)
    assert :ok = deliver(action)
    assert_receive :warned
    refute_received :warned
    assert Repo.reload!(action).status == :done
    apply_strike(m)
    assert :ok = catch_up()
    assert Enum.map(warnings(), & &1.id) == [action.id]
  end

  test "admin confirmation at two strikes and a transport retry reuse the warning" do
    m = member()
    historical(m)
    msg = review_message(m, %{group_jid: @group})
    assert {:ok, _} = Moderation.confirm_review(msg.id, "admin")
    assert [warning] = warnings()

    test_pid = self()

    Req.Test.stub(Bridge, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test_pid, {:attempt, Jason.decode!(body)})
      conn |> Plug.Conn.put_status(502) |> Req.Test.json(%{"error" => "timeout"})
    end)

    assert {:error, _} = deliver(warning)
    assert_receive {:attempt, first}

    Req.Test.stub(Bridge, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      assert Jason.decode!(body) == first
      Req.Test.json(conn, %{"ok" => true})
    end)

    assert :ok = deliver(warning)
    assert Repo.reload!(warning).status == :done
  end

  test "catch-up selects existing members with exactly two active strikes in Devs Norte" do
    eligible = member()
    historical(eligible)
    last = historical(eligible)
    historical(eligible, group: "another@g.us")

    for different <- [:expired, :voided, :outside, :removed, :removal_pending, :three] do
      m = member(if different == :removed, do: %{status: :removed}, else: %{})
      historical(m)

      case different do
        :expired ->
          historical(m, inserted_at: DateTime.add(DateTime.utc_now(:second), -91, :day))

        :voided ->
          historical(m, voided_at: DateTime.utc_now(:second))

        :outside ->
          historical(m, group: "another@g.us")

        :removed ->
          historical(m)

        :removal_pending ->
          historical(m)
          action(m, %{group_jid: @group, kind: :remove_member, status: :pending})

        :three ->
          historical(m)
          historical(m)
      end
    end

    assert :ok = catch_up()
    assert [warning] = warnings()
    assert warning.member_id == eligible.id and warning.message_id == last.message_id
  end

  test "rechecks eligibility when a strike is voided or a third strike arrives before delivery" do
    Req.Test.stub(Bridge, fn _ -> flunk("ineligible warning was sent") end)

    for change <- [:void, :third] do
      m = member()
      first = historical(m)
      historical(m)
      assert :ok = catch_up()
      warning = Repo.get_by!(Action, kind: :warn_member, member_id: m.id)

      case change do
        :void -> Moderation.void_infringement(first.id, "admin")
        :third -> apply_strike(m)
      end

      assert :ok = deliver(warning)
      assert Repo.reload!(warning).status == :skipped
    end
  end

  test "a departed or promoted recipient is skipped, and dry run queues no new warning" do
    m = member()
    historical(m)
    historical(m)
    catch_up()
    [warning] = warnings()

    Req.Test.stub(Bridge, fn conn ->
      conn |> Plug.Conn.put_status(409) |> Req.Test.json(%{"error" => "ineligible_recipient"})
    end)

    assert :ok = deliver(warning)
    assert Repo.reload!(warning).status == :skipped

    Application.put_env(
      :devsnorte_admin_bot,
      :moderation,
      Keyword.put(Application.fetch_env!(:devsnorte_admin_bot, :moderation), :enforcement, false)
    )

    other = member()
    historical(other)
    historical(other)
    assert :ok = catch_up()
    assert length(warnings()) == 1
  end
end
