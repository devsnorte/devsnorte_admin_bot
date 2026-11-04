defmodule DevsnorteAdminBot.ModerationFixtures do
  @moduledoc "Direct-insert helpers for dashboard tests."

  alias DevsnorteAdminBot.Moderation.{Action, Infringement, Member, Message, MessageMedia}
  alias DevsnorteAdminBot.Repo

  def member(attrs \\ %{}) do
    n = System.unique_integer([:positive])

    Repo.insert!(
      struct!(
        Member,
        Map.merge(%{jid: "#{n}@lid", name: "Membro #{n}", phone: "5591#{n}"}, Map.new(attrs))
      )
    )
  end

  def message(member, attrs \\ %{}) do
    n = System.unique_integer([:positive])

    Repo.insert!(
      struct!(
        Message,
        Map.merge(
          %{
            id: "MSG#{n}",
            group_jid: "120363@g.us",
            member_id: member.id,
            sender_is_admin: false,
            kind: :text,
            text: "texto #{n}",
            sent_at: DateTime.utc_now(:second)
          },
          Map.new(attrs)
        )
      )
    )
  end

  @png <<137, 80, 78, 71, 13, 10, 26, 10>>

  @doc "Attaches images (`[{mime, bytes}]`, default one PNG) to a message, in order."
  def media(message, items \\ [{"image/png", @png}]) do
    items
    |> Enum.with_index()
    |> Enum.each(fn {{mime, data}, position} ->
      Repo.insert!(%MessageMedia{
        message_id: message.id,
        position: position,
        mime: mime,
        data: data
      })
    end)

    message
  end

  def review_message(member, attrs \\ %{}) do
    verdict = %{
      "violation" => true,
      "category" => "piracy",
      "confidence" => "high",
      "reason_pt" => "Vende IPTV",
      "review_reason" => "admin_status_unknown"
    }

    message(
      member,
      Map.merge(%{status: :review, sender_is_admin: nil, verdict: verdict}, Map.new(attrs))
    )
  end

  def infringement(member, attrs \\ %{}) do
    Repo.insert!(
      struct!(
        Infringement,
        Map.merge(
          %{member_id: member.id, category: :piracy, reason: "motivo", created_by: "bot"},
          Map.new(attrs)
        )
      )
    )
  end

  def action(member, attrs \\ %{}) do
    Repo.insert!(
      struct!(
        Action,
        Map.merge(
          %{
            kind: :remove_member,
            group_jid: "120363@g.us",
            member_id: member.id,
            created_by: "bot"
          },
          Map.new(attrs)
        )
      )
    )
  end
end
