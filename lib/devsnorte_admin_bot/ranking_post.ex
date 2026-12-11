defmodule DevsnorteAdminBot.RankingPost do
  @moduledoc "One durable WhatsApp announcement per group and local posting date."
  use Ecto.Schema

  schema "ranking_posts" do
    field :group_jid, :string
    field :posting_date, :date
    field :text, :string
    field :sent_at, :utc_datetime
  end
end
