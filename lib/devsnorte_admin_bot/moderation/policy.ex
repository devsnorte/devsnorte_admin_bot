defmodule DevsnorteAdminBot.Moderation.Policy do
  @moduledoc """
  The only place that turns a verdict into an outcome. Pure: no I/O, no model calls.
  `active_strikes` = non-voided infringements in the strike window, excluding this one.
  """

  @type outcome :: :none | :review | :strike | :strike_and_ban | :ban

  @spec decide(map(), non_neg_integer()) :: outcome()
  def decide(%{"violation" => false}, _active_strikes), do: :none
  # Sales and group Status posts need a human. Once an admin confirms (`confirm_review/2` stamps
  # "confirmed_by"), the verdict falls through to the strike clauses like any other category.
  def decide(%{"category" => category} = verdict, _active_strikes)
      when category in ["sales", "group_status"] and not is_map_key(verdict, "confirmed_by"),
      do: :review

  def decide(%{"confidence" => c}, _active_strikes) when c != "high", do: :review
  def decide(%{"category" => "none"}, _active_strikes), do: :review
  def decide(verdict, active_strikes) do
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
