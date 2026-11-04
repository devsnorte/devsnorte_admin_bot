defmodule DevsnorteAdminBot.Moderation.Screen do
  @moduledoc "Cheap first pass with TypeSafe Jev. Decides only whether Claude needs to look."

  @context "a message posted in a WhatsApp group of Brazilian software developers; the text is usually Portuguese"

  @questions [
    category:
      {"Which category best describes `message.text`, #{@context}?",
       %{
         bet:
           "Promotes or links to betting, gambling, casinos, sports-betting apps or 'bet' sites",
         piracy:
           "Offers or shares paid books, courses, software or other paid material for free, or pirated content; not free or open material",
         political:
           "Political content: parties, politicians, elections, government, political ideology or political memes; not tech policy or regulation news",
         conduct:
           "Insults, harassment, slurs, discrimination, threats, sexual content or personal attacks on someone",
         sales:
           "Sells or advertises a product or service, asks people to contact privately ('chama no pv') to buy, lists prices or plans; not job posts, community events or free/open-source projects",
         ok:
           "Normal conversation, technical questions, job posts, articles, events, greetings, or anything that fits none of the other categories"
       }},
    bet: "Does `message.text` promote or link to betting, gambling or casino sites or apps?",
    piracy:
      "Does `message.text` offer or share paid books, courses, software or material for free, or pirated content?",
    political:
      "Is `message.text` political content about parties, politicians, elections, government or political ideology?",
    conduct:
      "Does `message.text` insult, harass, threaten or discriminate against a person or group?",
    sales:
      "Does `message.text` sell or advertise a product or service, ask people to contact privately ('chama no pv') to buy, or list prices or plans? Job posts, community events and free or open-source projects do not count."
  ]

  @nouls [:bet, :piracy, :political, :conduct, :sales]

  def screen(text) do
    Jev.HTTP.post(%{message: %{text: text}}, @questions)
  end

  @doc "True when Claude must confirm: a non-ok category or any rule above the threshold.
  A missing noul counts as 1.0: when unsure, Claude looks."
  def flagged?(reply, threshold \\ configured_threshold()) do
    reply.category != :ok or Enum.any?(@nouls, &(Map.get(reply, &1, 1.0) >= threshold))
  end

  defp configured_threshold do
    Application.fetch_env!(:devsnorte_admin_bot, :moderation)[:screen_threshold]
  end
end
