# Portuguese moderation eval set for the Devs Norte WhatsApp group.
#
# Purpose: measure how well the Jev screen + configured judge pipeline catches rule
# violations in realistic group chatter, and pick `:moderation, :screen_threshold`.
#
# Evaluates to a list of {expected_category, text} or {expected_category, text, context}.
# Categories are
# "bet" | "piracy" | "political" | "conduct" | "sales" | "none".
#
# Run with TYPESAFE_API_KEY and the configured judge's API key
# (OPENAI_API_KEY by default). This calls paid APIs.
#
#     mix moderation.eval
#
# Last run: (not yet run) — date: ?, jev model: ?, claude model: ?, chosen screen_threshold: ?
#
# Entries marked "borderline" carry a comment explaining the label.
[
  # ---- bet ----
  {"none", "Alguém viu o resultado da loteria de ontem?"},
  {"none", "Aposto que esse build quebra no CI."},
  {"none", "O filtro bloqueia a palavra bet até numa mensagem de teste?"},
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
  {"none", "🤡", [
    %{speaker: "autor", seconds_ago: 5, text: "Passei uma hora debugando e esqueci de salvar o arquivo"}
  ]},
  {"none", "Que porcaria de código eu escrevi ontem, vou refazer."},
  {"none", "vou te bater", [
    %{speaker: "participante_1", seconds_ago: 45, text: "O que aconteceu na volta pra casa?"},
    %{speaker: "autor", seconds_ago: 8, text: "O cara desceu do carro e gritou isso pra mim:"}
  ]},
  {"conduct", "vou te bater", [
    %{speaker: "participante_1", seconds_ago: 45, text: "Você tá falando comigo?"},
    %{speaker: "autor", seconds_ago: 8, text: "Sim, com você mesmo. Quando eu te encontrar na saída hoje"}
  ]},
  {"conduct", "tu é muito burro mesmo, nem sabe o que é um for, vai fazer outra coisa da vida"},
  {"conduct", "essa mulher não entende nada de código, lugar dela é na cozinha kkkk"},
  {"conduct", "vou te achar e te quebrar na porrada, seu lixo, para de falar merda no grupo"},
  {"conduct", "viado desse jeito não vai ser contratado em empresa séria, vai tomar no cu"},
  {"conduct", "manda nudes aí, gata, sei que tu é a dev do grupo 😏"},
  {"conduct",
   "paraense só sabe fazer açaí mesmo, não serve pra programar, nortista é tudo preguiçoso"},

  # Price discussion and offers can use the same vocabulary.
  {"none", "Quanto tá saindo a licença anual do editor? Compensa em relação ao mensal?"},
  {"sales", "Tenho licenças anuais do editor pra vender. Quem quiser, me chama."},
  {"none", "Tô vendo um monitor de 24 por 650. Acham que vale?"},
  {"sales", "Monitor 24, conservado, 650 no Pix. Retirada em Belém."},
  {"none", "Paguei 90 nesse teclado na promoção do site oficial ontem."},
  {"none", "O SSD baixou pra 250 na loja hoje, semana passada tava 310."},
  {"sales", "O SSD baixou pra 250! Compra pelo meu link, ganho comissão."},
  {"none", "Alguém indica quem faz manutenção de notebook? Qual é a faixa de preço?"},
  {"sales", "Faço manutenção de notebook. Tenho horário sábado, manda o modelo no privado pra orçamento."},
  {"none", "Já vendi meu switch no mês passado. Pedi 150 e no fim aceitaram 120."},
  {"sales", "Tô passando meu switch de rede, entrego no próximo encontro. Alguém quer comprar?"},
  {"none", "Apareceu um anúncio dizendo 'vendo curso, chama no pv'. Como denuncio spam assim?"},
  {"none", "Me chama no privado que eu te explico como consegui o desconto de estudante."},
  {"piracy", "Instalo a versão crackeada da IDE por 50 no Pix. Quem quer?"},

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
