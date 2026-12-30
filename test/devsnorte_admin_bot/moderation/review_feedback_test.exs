defmodule DevsnorteAdminBot.Moderation.ReviewFeedbackTest do
  use DevsnorteAdminBot.DataCase, async: false
  import DevsnorteAdminBot.ModerationFixtures

  alias DevsnorteAdminBot.Moderation
  alias DevsnorteAdminBot.Moderation.{Action, ActionWorker, Infringement, ReviewFeedback}

  @verdict %{
    "violation" => true,
    "standalone_violation" => true,
    "category" => "conduct",
    "confidence" => 99,
    "reason_pt" => "Insulto em tom de brincadeira."
  }

  setup do
    now = DateTime.utc_now(:second)
    current = message(member(), %{sender_is_admin: false, sent_at: DateTime.add(now, 60)})
    %{current: current, now: now}
  end

  test "a missing explanation or expressed doubt blocks even a high-confidence penalty", %{
    current: current
  } do
    for reason <- ["  ", "Parece haver um ataque pessoal."] do
      assert ReviewFeedback.reason(current, %{@verdict | "reason_pt" => reason}) ==
               "unclear_reason"
    end

    assert {:ok, :review} =
             Moderation.apply_verdict(
               current,
               nil,
               %{@verdict | "reason_pt" => "Pode ser uma ofensa."},
               "bot"
             )

    assert Repo.all(Infringement) == []
    refute_enqueued(worker: ActionWorker)
  end

  test "a dismissed rationale can require a new review, without copying the prior case", %{
    current: current
  } do
    prior = review_message(member(), %{verdict: %{@verdict | "reason_pt" => "Piada ofensiva."}})
    assert :ok = Moderation.dismiss_review(prior.id, "moderator@example.org")

    assert {:ok, :review} = Moderation.apply_verdict(current, nil, @verdict, "bot")

    assert Repo.reload!(current).verdict ==
             Map.put(@verdict, "review_reason", "similar_correction")

    assert Repo.all(Infringement) == []
    assert Repo.all(Action) == []
    refute_enqueued(worker: ActionWorker)

    assert {:ok, :strike} = Moderation.confirm_review(current.id, "admin@example.org")
    assert [%Action{kind: :delete_message}] = Repo.all(Action)
  end

  test "only an accepted appeal counts and its private text never determines the match", %{
    current: current
  } do
    owner = member()
    prior = message(owner, %{status: :violation, verdict: @verdict})
    strike = infringement(owner, %{message_id: prior.id})
    assert :ok = Moderation.request_review([owner.jid], strike.id, "Era uma citação.")
    assert is_nil(ReviewFeedback.reason(current, @verdict))

    assert :ok = Moderation.decide_appeal(strike.id, "void", "admin")
    assert ReviewFeedback.reason(current, @verdict) == "similar_correction"

    assert is_nil(
             ReviewFeedback.reason(current, %{@verdict | "reason_pt" => "Citação ofensiva."})
           )
  end

  test "the context missed by the judge matters only after an admin accepts the appeal", %{
    current: current
  } do
    owner = member()
    verdict = %{@verdict | "reason_pt" => "Ataque pessoal direto."}
    prior = message(owner, %{status: :violation, verdict: verdict})
    strike = infringement(owner, %{message_id: prior.id, category: :conduct})

    for invalid <- ["arbitrary", ["humor"], %{"tag" => "quote"}] do
      assert {:error, :invalid} =
               Moderation.request_review([owner.jid], strike.id, "pedido", invalid)
    end

    assert {:error, :invalid} =
             Moderation.request_review([owner.jid], strike.id, "mensagem\u202Eoculta")

    assert :ok = Moderation.request_review([owner.jid], strike.id, "Uma citação.", "humor")
    assert is_nil(ReviewFeedback.reason(current, @verdict))
    assert :ok = Moderation.decide_appeal(strike.id, "void", "admin")

    assert is_nil(
             ReviewFeedback.reason(current, %{@verdict | "reason_pt" => "Citação ofensiva."})
           )

    assert is_nil(ReviewFeedback.reason(%{current | group_jid: "other@g.us"}, @verdict))
    assert is_nil(ReviewFeedback.reason(%{current | kind: :sticker}, @verdict))

    assert is_nil(
             ReviewFeedback.reason(
               %{current | sent_at: DateTime.add(current.sent_at, 8, :day)},
               @verdict
             )
           )

    assert {:ok, :review} = Moderation.apply_verdict(current, nil, @verdict, "bot")

    assert Repo.reload!(current).verdict ==
             Map.put(@verdict, "review_reason", "similar_correction")

    assert Repo.all(Action) == []
  end

  test "an upheld appeal cannot influence another case", %{current: current} do
    owner = member()
    prior = message(owner, %{status: :violation, verdict: @verdict})
    strike = infringement(owner, %{message_id: prior.id, category: :conduct})
    assert :ok = Moderation.request_review([owner.jid], strike.id, "pedido", "humor")
    assert :ok = Moderation.decide_appeal(strike.id, "uphold", "admin")
    assert is_nil(ReviewFeedback.reason(current, @verdict))
  end

  test "mentioning a lottery or a bet is insufficient evidence of promotion", %{current: current} do
    for reason <- [
          "A mensagem faz referência direta a aposta, sem contexto adicional.",
          "Comenta o resultado de uma loteria.",
          "Divulga notícia sobre um cassino.",
          "Não promove um cassino."
        ] do
      verdict = %{@verdict | "category" => "bet", "reason_pt" => reason}
      assert ReviewFeedback.reason(current, verdict) == "bet_without_promotion"
    end

    verdict = %{@verdict | "category" => "bet", "reason_pt" => "Menciona uma bet."}
    assert {:ok, :review} = Moderation.apply_verdict(current, nil, verdict, "bot")
    assert Repo.all(Infringement) == []
    assert Repo.all(Action) == []
  end

  test "a reaction with no words needs a human to check the target" do
    reaction = message(member(), %{text: "🤡"})
    verdict = %{@verdict | "reason_pt" => "Emoji ofensivo dirigido a alguém."}
    assert {:ok, :review} = Moderation.apply_verdict(reaction, nil, verdict, "bot")
    assert Repo.reload!(reaction).verdict["review_reason"] == "unclear_target"
    assert Repo.all(Infringement) == []
    assert Repo.all(Action) == []
  end

  test "one word and a mention need context for insults, without exempting threats" do
    reply = message(member(), %{text: "@1234567890 ridículo!"})
    insult = %{@verdict | "reason_pt" => "Insulto ao participante mencionado."}
    assert ReviewFeedback.reason(reply, insult) == "unclear_target"
    assert is_nil(ReviewFeedback.reason(%{reply | text: "Você é ridículo!"}, insult))

    threat = %{@verdict | "reason_pt" => "Ameaça direta de agressão."}
    assert is_nil(ReviewFeedback.reason(%{reply | text: "@1234567890 morra!"}, threat))
  end

  test "unrelated, old and later decisions cannot affect the outcome", %{
    current: current,
    now: now
  } do
    for attrs <- [
          %{group_jid: "other@g.us"},
          %{kind: :image},
          %{verdict: %{@verdict | "category" => "political"}},
          %{verdict: %{@verdict | "reason_pt" => "Insulto direto."}},
          %{sent_at: DateTime.add(now, -8, :day)},
          %{sent_at: DateTime.add(now, 120)}
        ] do
      prior = review_message(member(), Map.put_new(attrs, :verdict, @verdict))
      assert :ok = Moderation.dismiss_review(prior.id, "admin")
    end

    assert {:ok, :strike} = Moderation.apply_verdict(current, nil, @verdict, "bot")
  end

  test "three corrected insults warrant review without extending that rule to threats", %{
    current: current
  } do
    insult = %{@verdict | "reason_pt" => "Xingamento dirigido a outro participante."}
    threat = %{@verdict | "reason_pt" => "Insulto e ameaça direta de agressão."}

    for verdict <- [insult, insult, threat] do
      prior = review_message(member(), %{verdict: verdict})
      assert :ok = Moderation.dismiss_review(prior.id, "admin")
    end

    assert is_nil(ReviewFeedback.reason(current, insult))
    prior = review_message(member(), %{verdict: %{@verdict | "reason_pt" => "Ataque pessoal."}})
    assert :ok = Moderation.dismiss_review(prior.id, "admin")
    assert ReviewFeedback.reason(current, insult) == "repeated_insult_corrections"
    assert is_nil(ReviewFeedback.reason(current, threat))

    assert is_nil(
             ReviewFeedback.reason(current, %{
               @verdict
               | "reason_pt" => "Insulto discriminatório."
             })
           )
  end

  test "a reference to the code of conduct does not imply a technical discussion", %{
    current: current
  } do
    verdict = %{@verdict | "reason_pt" => "Desqualifica outra pessoa em uma discussão técnica."}
    prior = review_message(member(), %{verdict: verdict})
    assert :ok = Moderation.dismiss_review(prior.id, "admin")

    assert ReviewFeedback.reason(current, %{verdict | "reason_pt" => "Insulto sobre software."}) ==
             "similar_correction"

    assert is_nil(
             ReviewFeedback.reason(current, %{
               verdict
               | "reason_pt" => "Insulto direto que viola o código de conduta."
             })
           )
  end
end
