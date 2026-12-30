defmodule DevsnorteAdminBot.Moderation.Judge.Anthropic do
  @moduledoc "Judge adapter for the Anthropic Messages API (structured outputs)."
  @behaviour DevsnorteAdminBot.Moderation.Judge

  alias DevsnorteAdminBot.Moderation.Judge

  @impl true
  def complete(system, user, schema, images) do
    settings = Judge.settings(:anthropic)

    body = %{
      model: settings[:model],
      max_tokens: 2048,
      system: system,
      output_config: %{effort: "low", format: %{type: "json_schema", schema: schema}},
      messages: [%{role: "user", content: content(user, images)}]
    }

    case Req.post(req(settings), url: "/v1/messages", json: body) do
      {:ok,
       %Req.Response{
         status: 200,
         body: %{"stop_reason" => "end_turn", "content" => content} = response
       }}
      when is_list(content) ->
        DevsnorteAdminBot.Operations.track(:anthropic, response)

        case Enum.reject(
               content,
               &match?(%{"type" => t} when t in ["thinking", "redacted_thinking"], &1)
             ) do
          [%{"type" => "text", "text" => json}] -> {:ok, json}
          _ -> {:error, {:invalid_verdict, :unexpected_output}}
        end

      {:ok, %Req.Response{status: 200}} ->
        {:error, {:invalid_verdict, :incomplete}}

      {:ok, %Req.Response{status: status}} ->
        {:error, {:http, status, :redacted}}

      {:error, exception} ->
        {:error, exception}
    end
  end

  defp content(user, []), do: user

  defp content(user, images) do
    blocks =
      for %{mime: mime, data: data} <- images do
        %{type: "image", source: %{type: "base64", media_type: mime, data: Base.encode64(data)}}
      end

    blocks ++ [%{type: "text", text: user}]
  end

  # config :req_options (e.g. a test plug, retry: false) overrides these defaults.
  defp req(settings) do
    [
      base_url: settings[:base_url],
      headers: [{"x-api-key", settings[:api_key]}, {"anthropic-version", "2026-10-21"}],
      redirect: false,
      retry: :transient,
      receive_timeout: 60_000
    ]
    |> Keyword.merge(settings[:req_options])
    |> Req.new()
  end
end
