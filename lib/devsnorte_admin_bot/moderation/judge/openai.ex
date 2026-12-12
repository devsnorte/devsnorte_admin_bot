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
      {:ok, %Req.Response{status: 200, body: %{"status" => "completed"} = body}} ->
        DevsnorteAdminBot.Operations.track(:openai, body)
        output_text(body["output"])

      {:ok, %Req.Response{status: 200, body: %{"status" => _} = body}} ->
        {:error, {:incomplete, body["incomplete_details"]}}

      {:ok, %Req.Response{status: status, body: body}} ->
        {:error, {:http, status, body}}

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

  defp output_text(output) do
    parts =
      for %{"type" => "message", "content" => content} <- List.wrap(output),
          part <- content,
          do: part

    case Enum.find(parts, &(&1["type"] in ["output_text", "refusal"])) do
      %{"type" => "output_text", "text" => json} -> {:ok, json}
      %{"type" => "refusal"} = part -> {:error, {:refusal, part["refusal"]}}
      nil -> {:error, :no_text_block}
    end
  end

  # config :req_options (e.g. a test plug, retry: false) overrides these defaults.
  defp req(settings) do
    [
      base_url: settings[:base_url],
      headers: [{"authorization", "Bearer #{settings[:api_key]}"}],
      retry: :transient,
      receive_timeout: 60_000
    ]
    |> Keyword.merge(settings[:req_options])
    |> Req.new()
  end
end
