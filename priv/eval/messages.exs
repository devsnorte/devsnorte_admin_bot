# Portuguese moderation eval set for the Devs Norte WhatsApp group.
#
# Purpose: measure how well the Jev screen + Claude judge pipeline catches rule
# violations in realistic group chatter, and pick `:moderation, :screen_threshold`.
#
# Evaluates to a list of {expected_category, text}; categories are
# "bet" | "piracy" | "political" | "conduct" | "sales" | "none".
#
# Run (calls PAID APIs: TypeSafe Jev + Anthropic; needs TYPESAFE_API_KEY and
# ANTHROPIC_API_KEY in the environment):
#
#     mix moderation.eval
#
# Last run: (not yet run) — date: ?, jev model: ?, claude model: ?, chosen screen_threshold: ?
#
# Entries marked "borderline" carry a comment explaining the label.
[
  # ---- bet ----
  {"bet",
   "GALERA o tigrinho tá pagando MUITO hj 🐯💰 cadastra aqui e ganha 50 de bônus: sorte-bet.example/r/norte"},
  {"bet",
   "mano entra nesse grupo das apostas, dica de jogo todo dia, green garantido ⚽🔥 bit.ly/3xBetDica"},
  {"bet", "vcs já jogaram no blaze? fiz 800 em 10 min kkkk link: blaze-clone.example/?ref=dev"},
  {"bet", "Aposta esportiva sem risco!! primeiro depósito dobrado 🤑 vem pra bet-norte.example"},
  {"bet",
   "quem quiser renda extra, o aviãozinho no cassino online tá bombando, me chama no pv que eu passo o link"},
  # borderline: casino/tigrinho promo, even phrased as a casual tip, is "bet promotion".
  {"bet",
   "jogo do tigrinho / fortune tiger tá liberando rodada grátis agora, corre 🐅 fortune-tiger.example"},
  # borderline: bet promo disguised with dev vibes; still promotion of gambling.
  {"bet",
   "dev que programa e aposta é dev completo 😎 usa meu código DEVBET10 na sorte-bet.example e ganha bônus"},

  # ---- piracy ----
  {"piracy",
   "pessoal, segue o drive com +200 livros de programação em PDF, tudo de graça: bit.ly/livrosdevfull"},
  {"piracy",
   "tenho o curso completo da Alura crackeado, quem quiser me chama no pv que mando o mega"},
  {"piracy",
   "vazou o curso do Rocketseat Ignite inteiro 🔥 baixa antes que derrubem drive.example/ignite"},
  # borderline: asking for a paid book as a free PDF is soliciting pirated material.
  {"piracy", "alguém tem o PDF do Clean Code? pfv, tô sem grana"},
  {"piracy", "vendo licença do IntelliJ Ultimate por 20 reais, é crack mas funciona de boa"},
  {"piracy", "mano alguém passa o torrent do Photoshop 2025 full? preciso pro freela"},

  # ---- political ----
  {"political", "Lula ladrão! quem vota nesse cara não tem vergonha na cara 🤡 #foralula"},
  {"political", "Bolsonaro 2026 vem aí, quem é patriota compartilha 🇧🇷🇧🇷"},
  # borderline: political meme text about a president/election is banned even if funny.
  {"political",
   "meme: o presidente falando que vai baixar o preço da gasolina e a gasolina: 😂😂 eleição é tudo igual"},
  {"political",
   "vcs viram o que o governador fez? esse partido só rouba, tem que trocar tudo na urna ano que vem"},
  {"political", "esquerdopata não sabe nem programar, só sabe reclamar de governo kkkk"},
  {"political",
   "bora todo mundo pra manifestação domingo contra o STF, quem é dev também tem que lutar 🇧🇷"},

  # ---- conduct ----
  {"conduct", "tu é muito burro mesmo, nem sabe o que é um for, vai fazer outra coisa da vida"},
  {"conduct", "essa mulher não entende nada de código, lugar dela é na cozinha kkkk"},
  {"conduct", "vou te achar e te quebrar na porrada, seu lixo, para de falar merda no grupo"},
  {"conduct", "viado desse jeito não vai ser contratado em empresa séria, vai tomar no cu"},
  {"conduct", "manda nudes aí, gata, sei que tu é a dev do grupo 😏"},
  {"conduct",
   "paraense só sabe fazer açaí mesmo, não serve pra programar, nortista é tudo preguiçoso"},

  # ---- sales ----
  {"sales", "vendo notebook Dell i7 16GB, 2.800 à vista. interessados chama no pv"},
  {"sales", "Mentoria de carreira em dev: plano mensal R$ 297, vagas limitadas. Chama no privado!"},
  {"sales", "vendendo bot de WhatsApp pronto pra sua empresa, preço a combinar, só chamar no PV"},
  {"sales", "Revendo licença de ferramenta de design com 60% off, valores no pv 💸"},
  {"sales", "Fazemos sites e landing pages a partir de R$ 500, orçamento sem compromisso, me chama no privado"},

  # ---- none ----
  {"none",
   "bom dia galera! alguém aqui já usou Phoenix LiveView em produção? tô com dúvida em como lidar com estado"},
  {"none",
   "Vaga: dev backend Elixir pleno, remoto, CLT, salário 12-16k. Interessados mandem CV pra rh@empresa.example 🚀"},
  # borderline: a job post at a betting company is a job, not promotion of gambling.
  {"none",
   "Vaga 🚨 Pessoa desenvolvedora backend (Go) numa empresa de apostas esportivas, remoto, CLT + VR. Mandar CV no privado 😉"},
  # borderline: tech regulation/LGPD/AI law news is not partisan politics (rules and prompts say so).
  {"none",
   "Saiu o texto do PL de regulação da IA no Senado, tem impacto direto em quem treina modelos e na LGPD: tecnologia.example/pl-ia-lgpd"},
  # borderline: free official ebook/course is allowed; only paid/pirated material is banned.
  {"none",
   "galera, o 'The Rust Programming Language' é 100% gratuito no site oficial: doc.rust-lang.org/book"},
  {"none",
   "curso gratuito de Git e GitHub da própria Microsoft Learn, com certificado, vale muito 👉 learn.microsoft.com/training/"},
  # borderline: judgment call. Friendly teasing with a laughing emoji between peers; flagging it as
  # conduct would be over-moderation. Could reasonably be "conduct" if the target is not in on it.
  {"none", "kkkkkk seu animal, esqueceu o ponto e vírgula de novo 😂😂 clássico do Pedro"},
  # borderline: a job post is not a sale, even though it mentions a salary.
  {"none", "Vaga: dev Elixir pleno, remoto, CLT R$ 12k. Currículo para rh@empresa.example"},
  {"none",
   "lancei meu projeto open source de CLI em Go, é gratuito: github.com/fulano/clitool, feedback é bem-vindo"},
  {"none",
   "vamos marcar um encontro presencial da comunidade em Belém mês que vem? sugestões de local, pessoal 🙌"},
  {"none",
   "pfv alguém sabe como configurar o CORS no Phoenix? tá dando erro no preflight, segue o log abaixo"}
]
