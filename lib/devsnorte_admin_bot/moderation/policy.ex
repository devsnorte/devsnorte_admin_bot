defmodule DevsnorteAdminBot.Moderation.Policy do
  @moduledoc """
  The only place that turns a verdict into an outcome. Pure: no I/O, no model calls.
  `active_strikes` = non-voided infringements in the strike window, excluding this one.
  """

  @type outcome :: :none | :review | :strike | :strike_and_ban | :ban

  @deletion_threshold 85
  def deletion_threshold, do: @deletion_threshold

  @spec decide(map(), non_neg_integer()) :: outcome()
  def decide(%{"violation" => false}, _active_strikes), do: :none
  def decide(%{"category" => "none"}, _active_strikes), do: :review

  def decide(%{"confirmed_by" => actor} = verdict, strikes) when is_binary(actor),
    do: penalty(verdict, strikes)

  def decide(%{"category" => category}, _) when category in ["sales", "group_status"], do: :review

  def decide(
        %{"violation" => true, "standalone_violation" => true, "confidence" => c} = verdict,
        strikes
      )
      when is_integer(c) and c > @deletion_threshold and c <= 100,
      do: penalty(verdict, strikes)

  def decide(_, _), do: :review

  defp penalty(verdict, active_strikes) do
    cond do
      not auto_ban?() -> :strike
      verdict["category"] == "bet" -> :ban
      active_strikes + 1 >= strike_limit() -> :strike_and_ban
      true -> :strike
    end
  end

  def auto_ban?, do: config(:auto_ban)
  def strike_limit, do: config(:strike_limit)

  def live_group_jid, do: config(:live_group_jid)

  def live_group?(group),
    do: is_binary(group) and group != "" and group == live_group_jid()

  def enforcement, do: config(:enforcement)
  def strike_window_days, do: config(:strike_window_days)

  defp config(key), do: Application.fetch_env!(:devsnorte_admin_bot, :moderation)[key]
end
