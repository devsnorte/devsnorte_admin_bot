defmodule DevsnorteAdminBot.Moderation.PolicyTest do
  use ExUnit.Case, async: true
  alias DevsnorteAdminBot.Moderation.Policy

  defp v(category, confidence, violation \\ true),
    do: %{"violation" => violation, "category" => category, "confidence" => confidence}

  test "no violation does nothing",
    do: assert(Policy.decide(v("none", "high", false), 0) == :none)

  test "uncertain goes to review",
    do: assert(Policy.decide(v("political", "medium"), 0) == :review)

  test "uncertain bet also goes to review",
    do: assert(Policy.decide(v("bet", "low"), 0) == :review)

  test "bet bans regardless of strikes", do: assert(Policy.decide(v("bet", "high"), 0) == :ban)
  test "first strike", do: assert(Policy.decide(v("piracy", "high"), 0) == :strike)
  test "second strike", do: assert(Policy.decide(v("piracy", "high"), 1) == :strike)
  test "third strike bans", do: assert(Policy.decide(v("conduct", "high"), 2) == :strike_and_ban)

  test "beyond the limit still bans",
    do: assert(Policy.decide(v("conduct", "high"), 5) == :strike_and_ban)

  test "sales always goes to review, whatever the confidence or strikes" do
    for confidence <- ["high", "medium", "low"], strikes <- [0, 2, 5] do
      assert Policy.decide(v("sales", confidence), strikes) == :review
    end
  end

  test "sales that is not a violation does nothing",
    do: assert(Policy.decide(v("sales", "high", false), 0) == :none)

  test "an admin-confirmed sales verdict is a strike like any other category" do
    confirmed = Map.put(v("sales", "high"), "confirmed_by", "admin@x")
    assert Policy.decide(confirmed, 0) == :strike
    assert Policy.decide(confirmed, 2) == :strike_and_ban
  end

  test "violation with category none is reviewed, never punished",
    do: assert(Policy.decide(v("none", "high"), 0) == :review)
end
