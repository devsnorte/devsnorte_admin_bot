defmodule Mix.Tasks.Moderation.Eval do
  @shortdoc "Evaluates moderation on priv/eval/messages.exs (calls PAID APIs)"

  @moduledoc """
  Runs every message in `priv/eval/messages.exs` through the Jev screen and, when
  flagged, the Claude judge, then prints a table, a summary and a threshold table
  to help choose `:moderation, :screen_threshold`.

  **This calls paid APIs** (TypeSafe Jev and the judge LLM) and needs
  `TYPESAFE_API_KEY` and the judge provider key (`OPENAI_API_KEY`, or `ANTHROPIC_API_KEY` with `JUDGE_PROVIDER=anthropic`) in the environment.

      mix moderation.eval
  """

  use Mix.Task

  alias DevsnorteAdminBot.Moderation.{Judge, Screen}

  @nouls [:bet, :piracy, :political, :conduct, :sales]
  @thresholds [0.05, 0.1, 0.15, 0.2, 0.3, 0.4, 0.5]

  @impl Mix.Task
  def run(_args) do
    Mix.Task.run("app.start")
    ensure_keys!()

    {messages, _} =
      Code.eval_file(Path.join(:code.priv_dir(:devsnorte_admin_bot), "eval/messages.exs"))

    results =
      Enum.map(messages, fn
        {expected, text} -> evaluate(expected, text, [])
        {expected, text, context} -> evaluate(expected, text, context)
      end)

    print_table(results)
    print_summary(results)
    print_thresholds(results)
  end

  defp ensure_keys! do
    missing =
      [
        {"TYPESAFE_API_KEY", Application.get_env(:jev, :api_key)},
        {"OPENAI_API_KEY or ANTHROPIC_API_KEY (per JUDGE_PROVIDER)",
         Judge.settings(Application.fetch_env!(:devsnorte_admin_bot, :judge)[:provider])[:api_key]}
      ]
      |> Enum.filter(fn {_, value} -> value in [nil, ""] end)
      |> Enum.map(&elem(&1, 0))

    if missing != [] do
      Mix.raise(
        "Missing #{Enum.join(missing, ", ")} in the environment; refusing to run the eval."
      )
    end
  end

  defp evaluate(expected, text, context) do
    base = %{expected: expected, text: text, jev: nil, flagged: nil, claude: nil, error: nil}

    case Screen.screen(text) do
      {:ok, reply} ->
        flagged = Screen.flagged?(reply)
        base = %{base | jev: jev_summary(reply), flagged: flagged}
        if flagged, do: judge(base, text, context), else: base

      {:error, reason} ->
        %{base | error: {:screen, reason}}
    end
  end

  defp judge(base, text, context) do
    case Judge.judge(text, [], context) do
      {:ok, verdict} -> %{base | claude: verdict}
      {:error, reason} -> %{base | error: {:judge, reason}}
    end
  end

  defp jev_summary(reply) do
    %{
      category: reply.category,
      nouls: Map.new(@nouls, &{&1, Map.fetch!(reply, &1)}),
      cost: get_in(reply, [:usage, :cost])
    }
  end

  # ---- pure parts (tested without APIs) ----

  @doc "The highest noul as `{name, value}`."
  def max_noul(%{nouls: nouls}), do: Enum.max_by(nouls, &elem(&1, 1))

  @doc "Final outcome of a recorded result: Claude's category when it confirmed a violation, else \"none\"; nil on error."
  def outcome(%{error: error}) when error != nil, do: nil
  def outcome(%{claude: %{"violation" => true, "category" => category}}), do: category
  def outcome(_), do: "none"

  @doc "One printable row (list of strings) for a recorded result."
  def row(%{error: error} = r) when error != nil do
    [r.expected, "ERROR", "-", "-", "-", "-", truncate(inspect(error), 60)]
  end

  def row(r) do
    {name, value} = max_noul(r.jev)
    claude = r.claude || %{}

    [
      r.expected,
      to_string(r.jev.category),
      "#{name}=#{format_float(value)}",
      if(r.flagged, do: "yes", else: "no"),
      claude["category"] || "-",
      if(r.claude, do: "#{claude["confidence"]}%", else: "-"),
      truncate(claude["reason_pt"] || "-", 60)
    ]
  end

  @doc "Summary numbers over recorded results; errored entries are counted but excluded from rates."
  def summary(results) do
    ok = Enum.filter(results, &is_nil(&1.error))
    judged = Enum.filter(ok, &(&1.flagged and &1.claude))

    %{
      total: length(results),
      errors: length(results) - length(ok),
      misses: for(r <- ok, r.expected != "none", not r.flagged, do: r),
      false_flags: for(r <- ok, r.expected == "none", r.flagged, do: r),
      judged: length(judged),
      agreed: Enum.count(judged, &(&1.claude["category"] == &1.expected)),
      outcomes: Enum.frequencies_by(ok, &outcome/1),
      jev_cost: ok |> Enum.map(& &1.jev.cost) |> Enum.reject(&is_nil/1) |> Enum.sum()
    }
  end

  @doc """
  For each candidate threshold: `{threshold, missed_violations, flagged_nones}`.
  Replays `Screen.flagged?/2` on the recorded category and nouls, so no new API calls.
  """
  def threshold_table(results, thresholds \\ @thresholds) do
    ok = Enum.filter(results, &is_nil(&1.error))

    for t <- thresholds do
      flagged? = fn r -> Screen.flagged?(Map.put(r.jev.nouls, :category, r.jev.category), t) end

      {t, Enum.count(ok, &(&1.expected != "none" and not flagged?.(&1))),
       Enum.count(ok, &(&1.expected == "none" and flagged?.(&1)))}
    end
  end

  # ---- printing ----

  defp print_table(results) do
    header = ["expected", "jev cat", "max noul", "flagged", "claude cat", "conf", "reason"]
    rows = [header | Enum.map(results, &row/1)]

    widths =
      for i <- 0..6, do: rows |> Enum.map(&(&1 |> Enum.at(i) |> String.length())) |> Enum.max()

    Enum.each(rows, fn row ->
      row
      |> Enum.zip(widths)
      |> Enum.map_join(" | ", fn {cell, w} -> String.pad_trailing(cell, w) end)
      |> Mix.shell().info()
    end)
  end

  defp print_summary(results) do
    s = summary(results)
    shell = Mix.shell()

    shell.info("\n== Summary ==")
    shell.info("Total: #{s.total} (errors: #{s.errors})")
    shell.info("Misses (violation not flagged): #{length(s.misses)}")
    Enum.each(s.misses, &shell.info("  - [#{&1.expected}] #{truncate(&1.text, 80)}"))
    shell.info("False flags (none but flagged): #{length(s.false_flags)}")
    Enum.each(s.false_flags, &shell.info("  - #{truncate(&1.text, 80)}"))

    rate = if s.judged == 0, do: "n/a", else: "#{Float.round(s.agreed / s.judged * 100, 1)}%"
    shell.info("Claude agreement on flagged: #{s.agreed}/#{s.judged} (#{rate})")
    shell.info("Final outcomes: #{inspect(s.outcomes)}")
    shell.info("Jev cost: #{s.jev_cost}  |  Claude cost: n/a (Judge does not expose usage)")
  end

  defp print_thresholds(results) do
    Mix.shell().info(
      "\n== Threshold candidates ==\nthreshold | missed violations | flagged nones"
    )

    for {t, missed, false_flags} <- threshold_table(results) do
      Mix.shell().info(
        "#{String.pad_trailing(to_string(t), 9)} | #{String.pad_trailing(to_string(missed), 17)} | #{false_flags}"
      )
    end
  end

  defp format_float(value), do: :erlang.float_to_binary(value * 1.0, decimals: 3)

  defp truncate(text, max) do
    text = String.replace(text, ~r/\s+/, " ")
    if String.length(text) > max, do: String.slice(text, 0, max - 1) <> "…", else: text
  end
end
