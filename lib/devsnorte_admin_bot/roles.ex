defmodule DevsnorteAdminBot.Roles do
  def role(actor) do
    config = Application.get_env(:devsnorte_admin_bot, :roles, [])
    email = String.downcase(actor)

    cond do
      email in Keyword.get(config, :readers, []) -> :reader
      email in Keyword.get(config, :moderators, []) -> :moderator
      true -> :admin
    end
  end

  def allowed?(actor, permission) do
    case role(actor) do
      :admin -> true
      :moderator -> permission in [:review, :stats]
      :reader -> permission == :stats
    end
  end
end
