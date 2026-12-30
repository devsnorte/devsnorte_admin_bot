defmodule DevsnorteAdminBot.Appeal do
  use Ecto.Schema

  schema "appeals" do
    belongs_to :infringement, DevsnorteAdminBot.Moderation.Infringement
    field :request, :string
    field :context, :string
    field :decision, :string
    field :reviewer, :string
    field :response, :string
    field :decided_at, :utc_datetime
    field :inserted_at, :utc_datetime
  end
end
