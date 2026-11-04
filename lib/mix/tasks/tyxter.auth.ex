defmodule Mix.Tasks.Tyxter.Auth do
  @shortdoc "Gets a Tyxter sandbox API key via device authorization and stores it in .env"
  @moduledoc """
  Runs Tyxter's agent API key device flow:

      mix tyxter.auth

  Prints an approval URL for the Tyxter owner/admin, polls until approved, then
  writes `TYXTER_API_KEY` to `.env` (gitignored). The secret is shown only once
  by Tyxter and is never printed here.
  """
  use Mix.Task

  alias DevsnorteAdminBot.Tyxter

  @scopes ~w(sandbox:write messages:send messages:read webhooks:write webhooks:read)
  @env_file ".env"

  @impl true
  def run(_args) do
    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:req)

    {:ok, auth} =
      Tyxter.create_device_authorization(%{
        client_name: "devsnorte_admin_bot (local dev)",
        environment: "sandbox",
        scopes: @scopes
      })
      |> ok_or_raise!()

    Mix.shell().info("""
    Approve this sandbox key in your browser (code #{auth["user_code"]}):

        #{auth["verification_uri_complete"]}
    """)

    deadline = System.monotonic_time(:second) + auth["expires_in"]
    secret = poll(auth["device_code"], auth["interval"], deadline)

    unless String.starts_with?(secret, "tx_sandbox_") do
      Mix.raise("Approved key is not a tx_sandbox_ key; refusing to store it.")
    end

    put_env_var(@env_file, "TYXTER_API_KEY", secret)
    Mix.shell().info("Saved TYXTER_API_KEY to #{@env_file}. Run `direnv allow` to load it.")
  end

  defp poll(device_code, interval, deadline) do
    if System.monotonic_time(:second) >= deadline, do: Mix.raise("Device authorization expired.")
    Process.sleep(interval * 1000)

    case Tyxter.poll_device_token(device_code) |> ok_or_raise!() do
      {:ok, %{"status" => "pending"} = pending} ->
        poll(device_code, max(interval, pending["interval"]), deadline)

      {:ok, %{"status" => "approved", "api_key" => %{"secret" => secret}}} ->
        secret
    end
  end

  defp ok_or_raise!({:ok, _} = ok), do: ok

  defp ok_or_raise!({:error, {status, %{"code" => code}}}),
    do: Mix.raise("Tyxter device authorization stopped: #{code} (HTTP #{status})")

  defp ok_or_raise!({:error, reason}), do: Mix.raise("Tyxter request failed: #{inspect(reason)}")

  defp put_env_var(path, key, value) do
    lines =
      case File.read(path) do
        {:ok, content} ->
          content
          |> String.split("\n", trim: true)
          |> Enum.reject(&String.starts_with?(&1, key <> "="))

        {:error, :enoent} ->
          []
      end

    File.write!(path, Enum.join(lines ++ ["#{key}=#{value}"], "\n") <> "\n")
    File.chmod!(path, 0o600)
  end
end
