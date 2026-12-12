defmodule Mix.Tasks.Moderation.EvalTest do
  use ExUnit.Case, async: true

  alias Mix.Tasks.Moderation.Eval

  @categories ~w(bet piracy political conduct sales none)

  defp result(expected, jev_cat, nouls, flagged, claude \\ nil) do
    base = %{bet: 0.0, piracy: 0.0, political: 0.0, conduct: 0.0, sales: 0.0}

    %{
      expected: expected,
      text: "t",
      jev: %{category: jev_cat, nouls: Map.merge(base, nouls), cost: 0.01},
      flagged: flagged,
      claude: claude,
      error: nil
    }
  end

  defp verdict(cat),
    do: %{
      "violation" => cat != "none",
      "category" => cat,
      "confidence" => "high",
      "reason_pt" => "r"
    }

  defp fixtures do
    [
      result("bet", :bet, %{bet: 0.9}, true, verdict("bet")),
      # missed at 0.2, caught at 0.1
      result("piracy", :ok, %{piracy: 0.15}, false),
      # flagged by category, Claude disagrees
      result("political", :political, %{political: 0.5}, true, verdict("none")),
      result("none", :ok, %{conduct: 0.3}, true, verdict("none")),
      result("none", :ok, %{}, false),
      %{result("none", :ok, %{}, false) | jev: nil, flagged: nil, error: {:screen, :boom}}
    ]
  end

  test "summary counts" do
    s = Eval.summary(fixtures())
    assert s.total == 6
    assert s.errors == 1
    assert [%{expected: "piracy"}] = s.misses
    assert [%{expected: "none", flagged: true}] = s.false_flags
    assert {s.judged, s.agreed} == {3, 2}
    assert s.outcomes == %{"bet" => 1, "none" => 4}
    assert_in_delta s.jev_cost, 0.05, 1.0e-9
  end

  test "threshold table" do
    # {threshold, missed violations, flagged nones}
    assert Eval.threshold_table(fixtures(), [0.1, 0.2, 0.4]) ==
             [{0.1, 0, 1}, {0.2, 1, 1}, {0.4, 1, 0}]
  end

  test "row formatting" do
    assert ["bet", "bet", "bet=0.900", "yes", "bet", "high", "r"] = Eval.row(hd(fixtures()))
    assert ["none", "ERROR" | _] = Eval.row(List.last(fixtures()))
  end

  test "eval set is well formed" do
    {messages, _} =
      Code.eval_file(Path.join(:code.priv_dir(:devsnorte_admin_bot), "eval/messages.exs"))

    assert length(messages) >= 30

    for example <- messages do
      {category, text, context} =
        case example do
          {c, t} -> {c, t, []}
          {c, t, history} -> {c, t, history}
        end

      assert category in @categories
      assert is_binary(text) and text != ""

      for turn <- context do
        %{speaker: speaker, text: excerpt, seconds_ago: age} = turn
        assert is_binary(speaker) and is_binary(excerpt) and is_integer(age) and age > 0
      end
    end

    counts = Enum.frequencies_by(messages, &elem(&1, 0))
    for c <- @categories, do: assert(counts[c] >= 5, "category #{c} has #{counts[c]}")
  end
end
