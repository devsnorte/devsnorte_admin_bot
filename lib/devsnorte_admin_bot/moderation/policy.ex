defmodule DevsnorteAdminBot.Moderation.Policy do
  @moduledoc """
  The only place that turns a verdict into an outcome. Pure: no I/O, no model calls.
  `active_strikes` = non-voided infringements in the strike window, excluding this one.
  """

  @type outcome :: :none | :review | :strike | :strike_and_ban | :ban

  @deletion_threshold 85
  def deletion_threshold, do: @deletion_threshold

  # Confirmation comes from the authorized review transaction, never a field in the verdict.
  @spec decide(map(), non_neg_integer(), :automatic | :confirmed) :: outcome()
  def decide(verdict, strikes, source \\ :automatic)
  def decide(%{"violation" => false}, _, _), do: :none
  def decide(%{"category" => "none"}, _, _), do: :review

  def decide(verdict, strikes, :confirmed), do: penalty(verdict, strikes)

  def decide(%{"confirmed_by" => _}, _, :automatic), do: :review

  def decide(
        %{
          "violation" => true,
          "standalone_violation" => true,
          "confidence" => c,
          "category" => category
        } = verdict,
        strikes,
        :automatic
      )
      when category in ~w(bet piracy political conduct audio voice_note sound_sticker) and
             is_integer(c) and c > @deletion_threshold and c <= 100,
      do: penalty(verdict, strikes)

  def decide(_, _, _), do: :review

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
