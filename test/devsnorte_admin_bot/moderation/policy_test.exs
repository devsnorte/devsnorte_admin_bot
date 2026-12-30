defmodule DevsnorteAdminBot.Moderation.PolicyTest do
  use ExUnit.Case, async: true
  alias DevsnorteAdminBot.Moderation.Policy

  defp v(category, confidence, violation \\ true),
    do: %{
      "violation" => violation,
      "standalone_violation" => true,
      "category" => category,
      "confidence" => confidence
    }

  test "no violation does nothing",
    do: assert(Policy.decide(v("none", 100, false), 0) == :none)

  test "automatic action requires an integer score above 85 and independent evidence" do
    for score <- [0, 84, 85, 85.5, 101, "high", "99", nil] do
      assert Policy.decide(v("political", score), 2) == :review
    end

    assert Policy.decide(v("political", 86), 0) == :strike
    assert Policy.decide(Map.delete(v("conduct", 99), "standalone_violation"), 0) == :review
    assert Policy.decide(Map.put(v("bet", 100), "standalone_violation", false), 2) == :review
  end

  test "uncertain bet also goes to review",
    do: assert(Policy.decide(v("bet", 30), 0) == :review)

  test "bet bans regardless of strikes", do: assert(Policy.decide(v("bet", 100), 0) == :ban)
  test "first strike", do: assert(Policy.decide(v("piracy", 100), 0) == :strike)
  test "second strike", do: assert(Policy.decide(v("piracy", 100), 1) == :strike)
  test "third strike bans", do: assert(Policy.decide(v("conduct", 100), 2) == :strike_and_ban)

  test "beyond the limit still bans",
    do: assert(Policy.decide(v("conduct", 100), 5) == :strike_and_ban)

  test "sales always goes to review, whatever the confidence or strikes" do
    for confidence <- [100, 85, 30], strikes <- [0, 2, 5] do
      assert Policy.decide(v("sales", confidence), strikes) == :review
    end
  end

  test "sales that is not a violation does nothing",
    do: assert(Policy.decide(v("sales", 100, false), 0) == :none)

  test "only the trusted confirmation path can override review" do
    confirmed = Map.put(v("sales", 100), "confirmed_by", "admin@x")
    assert Policy.decide(confirmed, 0) == :review
    assert Policy.decide(Map.put(v("conduct", 100), "confirmed_by", "admin@x"), 2) == :review
    assert Policy.decide(confirmed, 0, :confirmed) == :strike
    assert Policy.decide(confirmed, 2, :confirmed) == :strike_and_ban
    assert Policy.decide(v("unexpected", 100), 2) == :review
  end

  test "violation with category none is reviewed, never punished",
    do: assert(Policy.decide(v("none", 100), 0) == :review)
end
