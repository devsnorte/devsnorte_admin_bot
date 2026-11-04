defmodule DevsnorteAdminBot.Tyxter.Webhook do
  @moduledoc "Signature verification and durable dedup for Tyxter webhook deliveries."

  require Logger
  alias DevsnorteAdminBot.Repo

  @tolerance_seconds 300

  @doc """
  HMAC-SHA256 over "<timestamp>.<raw_body>" with the signing secret used verbatim
  as UTF-8, hex-encoded; timestamp within 5 minutes. Mirrors the official
  `tyxter/webhook-verifier`. A missing secret fails closed.
  """
  def valid_signature?(secret, timestamp, raw_body, signature, now \\ System.system_time(:second))

  def valid_signature?(secret, timestamp, raw_body, signature, now)
      when is_binary(secret) and secret != "" do
    with {ts, ""} <- Integer.parse(timestamp),
         true <- abs(now - ts) <= @tolerance_seconds do
      expected =
        :crypto.mac(:hmac, :sha256, secret, [timestamp, ".", raw_body])
        |> Base.encode16(case: :lower)

      Plug.Crypto.secure_compare(expected, signature)
    else
      _ -> false
    end
  end

  def valid_signature?(_secret, _timestamp, _raw_body, _signature, _now), do: false

  @doc "Records a verified delivery. Returns `:new` the first time, `:duplicate` after."
  def record(webhook_id, %{"type" => type} = event, raw_body) do
    {count, _} =
      Repo.insert_all(
        "tyxter_webhook_events",
        [
          %{
            id: webhook_id,
            type: type,
            payload: raw_body,
            inserted_at: DateTime.utc_now(:second)
          }
        ],
        on_conflict: :nothing,
        conflict_target: :id
      )

    if count == 1 do
      handle(event)
      :new
    else
      :duplicate
    end
  end

  # Bot logic goes here. Keep it fast: the receiver must answer 2xx quickly.
  defp handle(%{"type" => "message.received", "data" => data}) do
    Logger.info("tyxter message.received id=#{data["id"]}")
  end

  defp handle(%{"type" => type}), do: Logger.debug("tyxter event #{type}")
end
