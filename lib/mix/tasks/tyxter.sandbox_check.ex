defmodule Mix.Tasks.Tyxter.SandboxCheck do
  @shortdoc "Proves a Tyxter sandbox send end to end"
  @moduledoc """
      mix tyxter.sandbox_check

  Checks sandbox readiness, simulates an inbound message from
  `TYXTER_TEST_RECIPIENT` (opening the 24h service window), sends a text reply,
  and prints the message id, trace id and current status. Sandbox only: free,
  never reaches a real phone.
  """
  use Mix.Task

  alias DevsnorteAdminBot.Tyxter

  @impl true
  def run(_args) do
    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:req)

    key = Application.fetch_env!(:devsnorte_admin_bot, :tyxter)[:api_key] || ""

    unless String.starts_with?(key, "tx_sandbox_"),
      do: Mix.raise("A tx_sandbox_ TYXTER_API_KEY is required.")

    recipient = System.get_env("TYXTER_TEST_RECIPIENT", "")

    unless recipient =~ ~r/^\+[1-9]\d{7,14}$/,
      do: Mix.raise("TYXTER_TEST_RECIPIENT must be E.164, e.g. +5591999999999")

    ready = ok!(Tyxter.sandbox_quickstart())
    sender = get_in(ready, ["sender", "default_sender_id"])

    unless sender && get_in(ready, ["capabilities", "send_outbound_messages"]) do
      Mix.raise("Sandbox is not send-ready. missing_scopes: #{inspect(ready["missing_scopes"])}")
    end

    ok!(Tyxter.simulate_inbound(recipient, sender, "Opening the Tyxter sandbox service window."))
    message = ok!(Tyxter.send_text(sender, recipient, "devsnorte_admin_bot sandbox check."))

    if message["status"] != "accepted",
      do: Mix.raise("Unexpected create status: #{message["status"]}")

    detail = ok!(Tyxter.get_message(message["id"]))

    Mix.shell().info(
      "message_id=#{message["id"]} trace_id=#{message["trace_id"]} status=#{detail["status"]}"
    )
  end

  defp ok!({:ok, body}), do: body

  defp ok!({:error, {status, %{"code" => code} = err}}),
    do: Mix.raise("Tyxter #{status} #{code}: #{err["message"]}")

  defp ok!({:error, reason}), do: Mix.raise("Tyxter request failed: #{inspect(reason)}")
end
