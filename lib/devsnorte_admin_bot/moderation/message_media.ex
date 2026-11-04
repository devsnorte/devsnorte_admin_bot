defmodule DevsnorteAdminBot.Moderation.MessageMedia do
  @moduledoc """
  An image of a message: the image itself, or up to 3 stills of an animated sticker/GIF,
  ordered by `position`. `data` is never selected by default (`load_in_query: false`), so
  dashboard preloads carry only `mime`/`position`; read blobs with `Moderation.get_media/2`
  or `Moderation.list_media/1`.
  """
  use Ecto.Schema

  alias DevsnorteAdminBot.Moderation.Message

  @mimes ~w(image/jpeg image/png image/webp image/gif)
  @max_items 3
  @max_bytes 5 * 1024 * 1024

  schema "message_media" do
    field :position, :integer
    field :mime, :string
    field :data, :binary, load_in_query: false

    belongs_to :message, Message, type: :string
  end

  @doc """
  Strictly decodes the bridge's `"media"` list (`[%{"mime", "data" => base64}]`, 1..3 items,
  each at most 5 MiB raw) into insertable rows (without `message_id`).
  """
  @spec decode(term()) :: {:ok, [map()]} | :error
  def decode(items) when is_list(items) and length(items) in 1..@max_items do
    items
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {item, position}, {:ok, acc} ->
      case decode_item(item) do
        {:ok, mime, data} -> {:cont, {:ok, [%{position: position, mime: mime, data: data} | acc]}}
        :error -> {:halt, :error}
      end
    end)
    |> case do
      {:ok, rows} -> {:ok, Enum.reverse(rows)}
      :error -> :error
    end
  end

  def decode(_other), do: :error

  defp decode_item(%{"mime" => mime, "data" => data}) when mime in @mimes and is_binary(data) do
    case Base.decode64(data) do
      {:ok, bin} when byte_size(bin) in 1..@max_bytes -> {:ok, mime, bin}
      _invalid -> :error
    end
  end

  defp decode_item(_other), do: :error
end
