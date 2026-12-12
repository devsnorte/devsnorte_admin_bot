defmodule DevsnorteAdminBot.Moderation.Action do
  use Ecto.Schema

  alias DevsnorteAdminBot.Moderation.{Member, Message}

  schema "actions" do
    field :kind, Ecto.Enum,
      values: [:delete_message, :remove_member, :warn_member, :warn_stickers]

    field :group_jid, :string

    field :status, Ecto.Enum,
      values: [:pending, :executing, :cancelled, :done, :skipped, :failed],
      default: :pending

    field :source, Ecto.Enum, values: [:manual, :stickers, :verdict], default: :manual
    belongs_to :infringement, DevsnorteAdminBot.Moderation.Infringement
    field :error, :string
    field :created_by, :string

    belongs_to :member, Member
    belongs_to :message, Message, type: :string

    timestamps(type: :utc_datetime)
  end
end
