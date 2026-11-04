defmodule DevsnorteAdminBot.Repo do
  use Ecto.Repo,
    otp_app: :devsnorte_admin_bot,
    adapter: Ecto.Adapters.SQLite3
end
