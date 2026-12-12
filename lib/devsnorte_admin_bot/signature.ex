defmodule DevsnorteAdminBot.Signature do
  @moduledoc """
  HMAC-SHA256 over "<unix_ts>.<raw_body>", hex-encoded, 5-minute tolerance.
  Used on both directions of the Phoenix <-> wa-bridge link. A missing secret fails closed.
  """

  @tolerance_seconds 300

  def envelope(path, nonce, key, body), do: "v2\nPOST\n#{path}\n#{nonce}\n#{key}\n" <> body

  def sign(secret, timestamp, body) do
    :crypto.mac(:hmac, :sha256, secret, [timestamp, ".", body]) |> Base.encode16(case: :lower)
  end

  def valid?(secret, timestamp, body, signature, now \\ System.system_time(:second))

  def valid?(secret, timestamp, body, signature, now)
      when is_binary(secret) and secret != "" and is_binary(signature) do
    with {ts, ""} <- Integer.parse(timestamp),
         true <- abs(now - ts) <= @tolerance_seconds do
      Plug.Crypto.secure_compare(sign(secret, timestamp, body), signature)
    else
      _ -> false
    end
  end

  def valid?(_secret, _timestamp, _body, _signature, _now), do: false
end
