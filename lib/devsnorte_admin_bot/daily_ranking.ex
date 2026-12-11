defmodule DevsnorteAdminBot.DailyRanking do
  @moduledoc "Posts the morning group ranking, retaining the exact text across delivery retries."
  use Oban.Worker, queue: :rankings, max_attempts: 5

  alias DevsnorteAdminBot.{Bridge, RankingPost, Rankings, Repo}
  alias DevsnorteAdminBot.Moderation.Policy

  @impl Oban.Worker
  def perform(%Oban.Job{inserted_at: scheduled}),
    do: publish(scheduled, DateTime.utc_now(:second))

  def publish(scheduled, now) do
    group = Policy.live_group_jid()
    date = Rankings.local_date(now)
    since_midnight = DateTime.diff(now, Rankings.day_start(date), :hour)
    hour = Application.fetch_env!(:devsnorte_admin_bot, :ranking_hour)

    if Policy.live_group?(group) and Rankings.local_date(scheduled) == date and
         since_midnight >= hour and since_midnight < 12 do
      with {:ok, post} <- snapshot(group, date), do: deliver(post, now)
    else
      :ok
    end
  end

  defp snapshot(group, date) do
    Repo.transaction(
      fn ->
        Repo.get_by(RankingPost, group_jid: group, posting_date: date) || prepare(group, date)
      end,
      mode: :immediate
    )
  end

  defp prepare(group, date) do
    case Rankings.yesterday_top_five(group, date) do
      [] ->
        nil

      rows ->
        text = format(rows, Date.add(date, -1))
        Repo.insert!(%RankingPost{group_jid: group, posting_date: date, text: text})
    end
  end

  defp deliver(nil, _now), do: :ok
  defp deliver(%RankingPost{sent_at: %DateTime{}}, _now), do: :ok

  defp deliver(post, now) do
    with :ok <- Bridge.post_ranking(post.group_jid, post.posting_date, post.text) do
      post |> Ecto.Changeset.change(sent_at: now) |> Repo.update!()
      :ok
    end
  end

  defp format(rows, date) do
    lines =
      Enum.map(rows, fn row ->
        unit = if row.score == 1, do: "ponto", else: "pontos"
        "#{row.place}º · #{public_name(row)} — #{row.score} #{unit}"
      end)

    Enum.join(
      [
        "Bom dia, Devs Norte! ☀️",
        "Ranking de ontem (#{Calendar.strftime(date, "%d/%m")})",
        "" | lines
      ],
      "\n"
    )
  end

  defp public_name(row) do
    raw = row.name || ""

    if String.contains?(raw, "@") or String.length(String.replace(raw, ~r/\D/u, "")) >= 7 do
      "Participante ##{row.member_id}"
    else
      clean = raw |> String.replace(~r/[^\p{L}\p{M}\p{N}'’-]+/u, " ") |> String.trim()
      # Limit codepoints so even a single long grapheme can't exceed the bridge payload.
      clean = clean |> String.to_charlist() |> Enum.take(45) |> List.to_string() |> String.trim()
      Rankings.name(%{row | name: clean})
    end
  end
end
