defmodule DevsnorteAdminBot.Moderation.Member do
  use Ecto.Schema
  import Ecto.Changeset

  alias DevsnorteAdminBot.Moderation.{Action, Infringement, Message}

  schema "members" do
    field :jid, :string
    field :phone, :string
    field :name, :string
    field :status, Ecto.Enum, values: [:active, :removed], default: :active
    field :removed_at, :utc_datetime
    field :active_strikes, :integer, virtual: true
    field :total_strikes, :integer, virtual: true

    has_many :messages, Message
    has_many :infringements, Infringement
    has_many :actions, Action

    timestamps(type: :utc_datetime)
  end

  def changeset(member, attrs) do
    member
    |> cast(attrs, [:jid, :phone, :name])
    |> validate_required([:jid])
    |> unique_constraint(:jid)
  end
end
