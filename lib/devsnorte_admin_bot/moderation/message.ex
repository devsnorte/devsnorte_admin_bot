defmodule DevsnorteAdminBot.Moderation.Message do
  use Ecto.Schema
  import Ecto.Changeset

  alias DevsnorteAdminBot.Moderation.{Action, Infringement, Member}

  @primary_key {:id, :string, autogenerate: false}
  schema "messages" do
    field :group_jid, :string
    field :sender_is_admin, :boolean, default: false
    field :kind, Ecto.Enum, values: [:text, :image, :sticker, :other]
    field :text, :string
    field :sent_at, :utc_datetime

    field :status, Ecto.Enum,
      values: [:pending, :ok, :skipped, :flagged, :review, :violation, :error],
      default: :pending

    field :screen, :map
    field :verdict, :map

    belongs_to :member, Member
    has_many :infringements, Infringement
    has_many :actions, Action

    timestamps(type: :utc_datetime)
  end

  def ingest_changeset(message, attrs) do
    message
    |> cast(attrs, [:id, :group_jid, :member_id, :sender_is_admin, :kind, :text, :sent_at])
    |> validate_required([:id, :group_jid, :member_id, :kind, :sent_at])
  end
end
