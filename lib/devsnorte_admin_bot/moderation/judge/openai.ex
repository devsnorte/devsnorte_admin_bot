defmodule DevsnorteAdminBot.Moderation.Judge.OpenAI do
  @moduledoc "Judge adapter for the OpenAI Responses API (strict structured outputs)."
  @behaviour DevsnorteAdminBot.Moderation.Judge

  alias DevsnorteAdminBot.Moderation.Judge

  @impl true
  def complete(system, user, schema, images) do
    settings = Judge.settings(:openai)

    body = %{
      store: false,
      model: settings[:model],
      instructions: system,
      input: input(user, images),
      reasoning: %{effort: "low"},
      max_output_tokens: 2048,
      text: %{format: %{type: "json_schema", name: "verdict", strict: true, schema: schema}}
    }

    case Req.post(req(settings), url: "/v1/responses", json: body) do
      {:ok,
       %Req.Response{status: 200, body: %{"status" => "completed", "output" => output} = body}}
      when is_list(output) ->
        DevsnorteAdminBot.Operations.track(:openai, body)

        case Enum.reject(output, &match?(%{"type" => "reasoning"}, &1)) do
          [%{"type" => "message", "content" => [%{"type" => "output_text", "text" => json}]}] ->
            {:ok, json}

          _ ->
            {:error, {:invalid_verdict, :unexpected_output}}
        end

      {:ok, %Req.Response{status: 200}} ->
        {:error, {:invalid_verdict, :incomplete}}

      {:ok, %Req.Response{status: status}} ->
        {:error, {:http, status, :redacted}}

      {:error, exception} ->
        {:error, exception}
    end
  end

  defp input(user, []), do: user

  defp input(user, images) do
    parts = for %{mime: mime, data: data} <- images, do: image_part(mime, data)
    [%{role: "user", content: [%{type: "input_text", text: user} | parts]}]
  end

  defp image_part(mime, data) do
    %{type: "input_image", image_url: "data:#{mime};base64,#{Base.encode64(data)}", detail: "low"}
  end

  # config :req_options (e.g. a test plug, retry: false) overrides these defaults.
  defp req(settings) do
    [
      base_url: settings[:base_url],
      headers: [{"authorization", "Bearer #{settings[:api_key]}"}],
      redirect: false,
      retry: :transient,
      receive_timeout: 60_000
    ]
    |> Keyword.merge(settings[:req_options])
    |> Req.new()
  end
end
