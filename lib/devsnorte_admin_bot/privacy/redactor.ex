defmodule DevsnorteAdminBot.Privacy.Redactor do
  def clean(text) when is_binary(text) do
    text
    |> String.replace(~r/[\p{L}\d._%+\-]+@[\p{L}\d.\-]+\.[\p{L}]{2,}/u, "[email]")
    |> String.replace(~r/(?<!\d)\+?\d(?:[ ().\-]*\d){9,14}(?!\d)/u, "[contato]")
    |> String.replace(~r/\b\d+(?:@lid|@s\.whatsapp\.net)\b/u, "[conta]")
  end

  def clean(list) when is_list(list), do: Enum.map(list, &clean/1)
  def clean(map) when is_map(map), do: Map.new(map, fn {k, v} -> {k, clean(v)} end)
  def clean(other), do: other
end
