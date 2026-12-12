defmodule DevsnorteAdminBot.Moderation.Message do
  use Ecto.Schema
  import Ecto.Changeset

  alias DevsnorteAdminBot.Moderation.{Action, Infringement, Member, MessageMedia}

  @primary_key {:id, :string, autogenerate: false}
  schema "messages" do
    field :group_jid, :string
    field :sender_jid, :string
    field :sender_is_admin, :boolean

    field :kind, Ecto.Enum,
      values: [
        :text,
        :image,
        :sticker,
        :sound_sticker,
        :voice_note,
        :audio,
        :group_status,
        :pdf,
        :other
      ]

    field :text, :string
    field :sent_at, :utc_datetime
    field :edited_at, :utc_datetime_usec
    field :awaiting_original, :boolean, default: false
    field :revision, :integer, default: 0

    field :status, Ecto.Enum,
      values: [:pending, :ok, :skipped, :flagged, :review, :violation, :error],
      default: :pending

    field :ranking_topic, Ecto.Enum,
      values: [:legacy, :technology, :community, :off_topic, :unclear]

    field :screen, :map
    field :verdict, :map

    # Decoded bridge media, set by `ingest_changeset/2` and persisted by `Moderation.ingest/1`.
    field :incoming_media, {:array, :map}, virtual: true

    belongs_to :member, Member
    has_many :media, MessageMedia, preload_order: [asc: :position]
    has_many :infringements, Infringement
    has_many :actions, Action

    timestamps(type: :utc_datetime)
  end

  @doc """
  Casts a bridge delivery. `"media"` (absent or null = none) is decoded strictly into
  `incoming_media`; malformed media is an error, since the bridge only sends what it validated.
  """
  def ingest_changeset(message, attrs) do
    {media, attrs} = Map.pop(attrs, "media")

    message
    |> cast(attrs, [:id, :group_jid, :sender_is_admin, :kind, :text, :sent_at, :edited_at])
    |> validate_required([:id, :group_jid, :member_id, :kind, :sent_at])
    |> put_media(media)
  end

  defp put_media(changeset, nil), do: changeset

  defp put_media(changeset, media) do
    case MessageMedia.decode(media) do
      {:ok, rows} -> put_change(changeset, :incoming_media, rows)
      :error -> add_error(changeset, :media, "is invalid")
    end
  end
end
