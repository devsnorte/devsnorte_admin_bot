defmodule DevsnorteAdminBot.Privacy.RetentionTest do
  use DevsnorteAdminBot.DataCase, async: false

  import DevsnorteAdminBot.ModerationFixtures
  alias DevsnorteAdminBot.{Appeal, Moderation, Privacy.Retention}

  setup do
    original = Retention.enabled?()
    on_exit(fn -> Application.put_env(:devsnorte_admin_bot, :retention_enabled, original) end)
    Application.put_env(:devsnorte_admin_bot, :retention_enabled, true)
    %{now: DateTime.utc_now(:second), member: member()}
  end

  defp run_cleanup, do: perform_job(Retention, %{})

  defp counts(now) do
    for {_label, {count, _bytes}} <- Retention.preview(now), do: count
  end

  test "simulation leaves expired content intact", %{now: now, member: m} do
    Application.put_env(:devsnorte_admin_bot, :retention_enabled, false)
    msg = m |> message(%{status: :ok, updated_at: DateTime.add(now, -8, :day)}) |> media()
    assert counts(now) == [1, 1, 0, 0, 0]
    assert :ok = run_cleanup()
    assert Repo.reload!(msg).text == msg.text
    assert Moderation.get_media(msg.id, 0)
    assert Retention.last_run() == nil
  end

  test "counts only expired content at each boundary, based on updates rather than original send time",
       %{now: now, member: m} do
    for seconds <- [0, 1] do
      for {days, status} <- [{1, :ok}, {7, :skipped}, {120, :violation}] do
        timestamp = now |> DateTime.add(-days, :day) |> DateTime.add(seconds)

        m
        |> message(%{
          sent_at: DateTime.add(now, -300, :day),
          status: status,
          updated_at: timestamp
        })
        |> media()
      end

      i = infringement(m)
      decided = now |> DateTime.add(-180, :day) |> DateTime.add(seconds)

      Repo.insert!(%Appeal{
        infringement_id: i.id,
        request: "olá",
        decision: "void",
        decided_at: decided,
        inserted_at: decided
      })
    end

    assert counts(now) == [1, 3, 1, 1, 1]
    assert counts(DateTime.add(now, 1)) == [2, 4, 2, 2, 2]
  end

  test "clears captions, classifier output and media independently across batches", %{
    now: now,
    member: m
  } do
    yesterday = DateTime.add(now, -2, :day)
    last_week = DateTime.add(now, -8, :day)
    recent = m |> message(%{updated_at: yesterday, status: :skipped}) |> media()

    old =
      message(m, %{
        updated_at: last_week,
        status: :ok,
        ranking_topic: :technology,
        screen: %{"category" => "ok"},
        verdict: %{"reason_pt" => "trecho privado"}
      })

    for _ <- 1..11 do
      m |> message(%{status: :ok, updated_at: yesterday, text: nil}) |> media()
    end

    assert :ok = run_cleanup()

    assert %{
             text: nil,
             screen: nil,
             verdict: nil,
             ranking_topic: :technology,
             updated_at: ^last_week
           } = Repo.reload!(old)

    assert Repo.reload!(recent).text == recent.text
    refute Moderation.get_media(recent.id, 0)
    assert counts(now) == [0, 0, 0, 0, 0]
    assert %{at: %DateTime{}, count: "13"} = Retention.last_run()
    assert :ok = run_cleanup()
    assert Retention.last_run().count == "0"
  end

  test "protects unfinished moderation, unresolved actions and open appeals", %{
    now: now,
    member: m
  } do
    old = DateTime.add(now, -200, :day)

    for status <- [:review, :flagged, :pending, :error] do
      m |> message(%{updated_at: old, status: status}) |> media()
    end

    for status <- [:pending, :executing, :failed] do
      msg = m |> message(%{updated_at: old, status: :violation}) |> media()
      action(m, %{status: status, message_id: msg.id})
    end

    msg = m |> message(%{updated_at: old, status: :violation}) |> media()
    i = infringement(m, %{message_id: msg.id})
    assert :ok = Moderation.request_review([m.jid], i.id, "rever")
    assert counts(now) == [0, 0, 0, 0, 0]
    assert :ok = run_cleanup()
    assert Repo.reload!(msg).text
    assert Moderation.get_media(msg.id, 0)
    assert Repo.reload!(i).reason == i.reason

    assert :ok = Moderation.decide_appeal(i.id, "uphold", "mod")
    assert :ok = run_cleanup()
    assert is_nil(Repo.reload!(msg).text)
    refute Moderation.get_media(msg.id, 0)
    assert %{reason: nil, upheld_by: "mod"} = Repo.reload!(i)
    assert Repo.one!(Appeal).request == "rever"
    assert Retention.last_run().count == "2"
  end

  test "deletes both copies of closed appeal text while keeping its decision", %{
    now: now,
    member: m
  } do
    old = DateTime.add(now, -181, :day)
    i = infringement(m, %{appeal: "cópia", appealed_at: old, upheld_at: old})

    appeal =
      Repo.insert!(%Appeal{
        infringement_id: i.id,
        request: "cópia",
        context: "quote",
        response: "resposta",
        inserted_at: old,
        decided_at: old,
        decision: "uphold"
      })

    assert counts(now) == [0, 0, 0, 0, 1]
    assert :ok = run_cleanup()

    assert %{request: nil, context: nil, response: nil, decision: "uphold", decided_at: ^old} =
             Repo.reload!(appeal)

    assert Repo.reload!(i).appeal == nil
    assert [%{requested: true, appeal: nil, upheld_at: ^old}] = Moderation.member_history([m.jid])
    assert {:error, :not_in_review} = Moderation.request_review([m.jid], i.id, "outra vez")
  end
end
