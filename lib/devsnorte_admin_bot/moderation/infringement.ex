defmodule DevsnorteAdminBot.Moderation.Infringement do
  use Ecto.Schema

  alias DevsnorteAdminBot.Moderation.{Member, Message}

  schema "infringements" do
    field :category, Ecto.Enum,
      values: [
        :bet,
        :piracy,
        :political,
        :conduct,
        :sales,
        :sound_sticker,
        :voice_note,
        :audio,
        :group_status
      ]

    field :appeal, :string
    field :appeal_context, :string, virtual: true
    field :appealed_at, :utc_datetime
    field :upheld_at, :utc_datetime
    field :upheld_by, :string
    field :rule_version, :string, default: "2026-12"
    field :decision_source, :string, default: "manual"
    field :reason, :string
    field :created_by, :string
    field :voided_at, :utc_datetime
    field :voided_by, :string

    belongs_to :member, Member
    belongs_to :message, Message, type: :string

    timestamps(type: :utc_datetime)
  end
end
