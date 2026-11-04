defmodule DevsnorteAdminBot.SignatureTest do
  use ExUnit.Case, async: true
  alias DevsnorteAdminBot.Signature

  @secret "s3cret"
  @now 1_800_000_000

  test "sign/3 and valid?/5 round-trip" do
    ts = Integer.to_string(@now)
    sig = Signature.sign(@secret, ts, ~s({"a":1}))
    assert Signature.valid?(@secret, ts, ~s({"a":1}), sig, @now)
  end

  test "rejects a changed body, a stale timestamp, a garbage timestamp and a missing secret" do
    ts = Integer.to_string(@now)
    sig = Signature.sign(@secret, ts, "body")
    refute Signature.valid?(@secret, ts, "body!", sig, @now)
    refute Signature.valid?(@secret, ts, "body", sig, @now + 301)
    refute Signature.valid?(@secret, "abc", "body", sig, @now)
    refute Signature.valid?(nil, ts, "body", sig, @now)
    refute Signature.valid?("", ts, "body", sig, @now)
  end
end
