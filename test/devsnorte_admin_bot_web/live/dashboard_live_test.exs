defmodule DevsnorteAdminBotWeb.DashboardLiveTest do
  use DevsnorteAdminBotWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import DevsnorteAdminBot.ModerationFixtures

  alias DevsnorteAdminBot.Bridge
  alias DevsnorteAdminBot.Moderation
  alias DevsnorteAdminBot.Moderation.{Action, ActionWorker, Infringement, Message}
  alias DevsnorteAdminBot.Repo

  # The bridge health call runs in an assign_async task, so the stub must be shared.
  setup {Req.Test, :set_req_test_from_context}

  setup do
    stub_bridge(%{"connected" => true, "logged_in" => true})
    :ok
  end

  defp stub_bridge(body), do: Req.Test.stub(Bridge, &Req.Test.json(&1, body))

  defp open(conn, path) do
    {:ok, view, _html} = live(conn, path)
    render_async(view)
    view
  end

  describe "shell" do
    test "shows nav, admin email and the review count", %{conn: conn} do
      review_message(member())
      html = conn |> open("/") |> render()

      assert html =~ "Membros"
      assert html =~ "Atividade"
      assert html =~ "dev@localhost"
      assert html =~ ~r/Revisão\s*<span[^>]*>\s*1\s*<\/span>/
    end

    test "warns when enforcement is off, not when on", %{conn: conn} do
      assert conn |> open("/") |> render() =~ "Modo de simulação"

      original = Application.fetch_env!(:devsnorte_admin_bot, :moderation)
      on_exit(fn -> Application.put_env(:devsnorte_admin_bot, :moderation, original) end)

      Application.put_env(
        :devsnorte_admin_bot,
        :moderation,
        Keyword.put(original, :enforcement, true)
      )

      refute conn |> open("/") |> render() =~ "Modo de simulação"
    end

    test "no bridge banner when healthy", %{conn: conn} do
      html = conn |> open("/") |> render()
      refute html =~ "WhatsApp desconectado"
      refute html =~ "Bridge inacessível"
    end

    test "shows the automatic removal pause while group rules remain active", %{conn: conn} do
      original = Application.fetch_env!(:devsnorte_admin_bot, :moderation)
      on_exit(fn -> Application.put_env(:devsnorte_admin_bot, :moderation, original) end)

      Application.put_env(
        :devsnorte_admin_bot,
        :moderation,
        Keyword.merge(original, enforcement: :group_rules, auto_ban: false)
      )

      html = conn |> open("/") |> render()
      assert html =~ "Remoções automáticas pausadas"
      refute html =~ "geram remoção"
      refute html =~ "Modo de simulação"
    end

    test "red banner when WhatsApp is logged out", %{conn: conn} do
      stub_bridge(%{"connected" => true, "logged_in" => false})
      assert conn |> open("/") |> render() =~ "WhatsApp desconectado — escaneie o QR de novo"
    end

    test "red banner when the bridge is unreachable", %{conn: conn} do
      Req.Test.stub(Bridge, &Plug.Conn.send_resp(&1, 500, "boom"))
      assert conn |> open("/") |> render() =~ "Bridge inacessível"
    end

    test "a broadcast from another process updates an open page", %{conn: conn} do
      view = open(conn, "/review")
      assert render(view) =~ "Nada para revisar."

      m = member(%{name: "Chegou Depois"})
      review_message(m, %{text: "vendo iptv"})
      Phoenix.PubSub.broadcast(DevsnorteAdminBot.PubSub, "moderation", {:moderation, :changed})

      html = render(view)
      assert html =~ "vendo iptv"
      assert html =~ ~r/Revisão\s*<span[^>]*>\s*1\s*<\/span>/
    end
  end

  describe "MembersLive" do
    test "filters by accent-insensitive name or formatted phone, including after updates", %{
      conn: conn
    } do
      joao = member(%{name: "João", phone: "559198761234"})
      ana = member(%{name: "Ana", phone: "559191111111"})
      view = open(conn, "/")
      search = element(view, "#member-search")

      assert has_element?(view, "nav a[aria-current=page]", "Membros")
      render_change(search, %{"q" => "JOAO"})
      assert has_element?(view, "#member-#{joao.id}")
      refute has_element?(view, "#member-#{ana.id}")

      another = member(%{name: "João Silva"})
      send(view.pid, {:moderation, :changed})
      assert has_element?(view, "#member-#{another.id}")
      refute has_element?(view, "#member-#{ana.id}")

      render_change(search, %{"q" => "(91) 9876-1234"})
      assert has_element?(view, "#member-#{joao.id}")
      refute has_element?(view, "#member-#{another.id}")
      render_change(search, %{"q" => "inexistente"})
      assert has_element?(view, "[role=status]", "Nenhum membro encontrado.")
      render_change(search, %{"q" => ""})
      assert has_element?(view, "#member-#{ana.id}")
    end

    test "lists members with strikes and status", %{conn: conn} do
      bob = member(%{name: "Bob", phone: "5591111"})
      infringement(bob)
      member(%{name: "Gone", status: :removed})

      html = conn |> open("/") |> render()
      assert html =~ "Bob"
      assert html =~ "5591111"
      assert html =~ "removido"
      assert html =~ ~s(href="/members/#{bob.id}")
    end
  end

  describe "MemberLive" do
    test "renders infringements, messages and actions", %{conn: conn} do
      m = member(%{name: "Fulano"})
      msg = message(m, %{text: "compre aqui", status: :violation})
      infringement(m, %{message_id: msg.id, reason: "venda de IPTV"})
      action(m, %{status: :failed, error: "bridge fora"})

      html = conn |> open("/members/#{m.id}") |> render()
      assert html =~ "Fulano"
      assert html =~ "venda de IPTV"
      assert html =~ "compre aqui"
      assert html =~ "violação"
      assert html =~ "bridge fora"
      assert html =~ "Anular strike"
      assert html =~ "data-confirm"
    end

    test "void removes the strike from the active list and counts", %{conn: conn} do
      m = member()
      i = infringement(m)
      view = open(conn, "/members/#{m.id}")

      html = view |> element("button", "Anular strike") |> render_click()

      assert html =~ "Strike anulado."
      assert html =~ "anulado por dev@localhost"
      refute html =~ "Anular strike"
      assert %{voided_by: "dev@localhost"} = Repo.get!(Infringement, i.id)
      assert [%{active_strikes: 0, total_strikes: 0}] = Moderation.list_members()
    end

    test "ban creates the action and enqueues the worker", %{conn: conn} do
      m = member()
      message(m, %{group_jid: "g1@g.us"})
      view = open(conn, "/members/#{m.id}")

      html = view |> element("button", "Banir") |> render_click()

      assert html =~ "Remoção do membro enfileirada."

      assert [
               %Action{kind: :remove_member, group_jid: "g1@g.us", created_by: "dev@localhost"} =
                 a
             ] =
               Repo.all(Action)

      assert_enqueued(worker: ActionWorker, args: %{action_id: a.id})
    end

    test "ban shows the refusal as an error flash", %{conn: conn} do
      m = member()
      view = open(conn, "/members/#{m.id}")

      assert view |> element("button", "Banir") |> render_click() =~ "Sem mensagens do membro"
      assert Repo.all(Action) == []
    end

    test "no ban button for a removed member", %{conn: conn} do
      m = member(%{status: :removed})
      refute conn |> open("/members/#{m.id}") |> render() =~ "Banir"
    end
  end

  describe "MemberLive media" do
    test "shows thumbnails in recent messages and infringements", %{conn: conn} do
      m = member()
      msg = m |> message(%{text: nil}) |> media()
      infringement(m, %{message_id: msg.id})

      html = conn |> open("/members/#{m.id}") |> render()
      assert length(String.split(html, ~s(src="/media/#{msg.id}/0"))) == 3
    end
  end

  describe "ReviewLive" do
    test "renders the item with category, confidence, reason and plain-Portuguese review reason",
         %{conn: conn} do
      m = member(%{name: "Suspeito"})
      review_message(m, %{text: "chama no pv"})

      html = conn |> open("/review") |> render()
      assert html =~ "Suspeito"
      assert html =~ "chama no pv"
      assert html =~ "Pirataria"
      assert html =~ "Confiança alta"
      assert html =~ "Vende IPTV"
      assert html =~ "status de admin desconhecido"
      assert html =~ "Confirmar"
      assert html =~ "Descartar"
    end

    test "distinguishes the deletion threshold from a context-dependent flag", %{conn: conn} do
      verdict = %{
        "category" => "conduct",
        "violation" => true,
        "confidence" => 85,
        "standalone_violation" => true,
        "reason_pt" => "Possível insulto."
      }

      threshold = review_message(member(), %{verdict: verdict})
      contextual = %{verdict | "confidence" => 96, "standalone_violation" => false}
      context = review_message(member(), %{verdict: contextual})
      view = open(conn, "/review")

      assert has_element?(view, "#review-#{threshold.id}", "Confiança 85%")
      assert has_element?(view, "#review-#{threshold.id}", "exige confiança acima de 85%")
      refute has_element?(view, "#review-#{threshold.id}", "Depende do contexto")
      assert has_element?(view, "#review-#{context.id}", "Confiança 96%")
      assert has_element?(view, "#review-#{context.id}", "Depende do contexto")
      refute has_element?(view, "#review-#{context.id}", "exige confiança acima de 85%")
    end

    test "explains why a confident verdict still needs review", %{conn: conn} do
      for reason <- ["unclear_reason", "similar_correction", "repeated_insult_corrections"] do
        review_message(member(), %{
          verdict: %{"category" => "conduct", "confidence" => 99, "review_reason" => reason}
        })
      end

      html = conn |> open("/review") |> render()
      assert html =~ "Justificativa inconclusiva"
      assert html =~ "Caso semelhante já descartado ou anulado"
      assert html =~ "Três ou mais casos de insulto descartados ou anulados"
    end

    test "shows every image of the message as a lazy thumbnail", %{conn: conn} do
      msg =
        member()
        |> review_message(%{text: nil})
        |> media([{"image/jpeg", "a"}, {"image/jpeg", "b"}])

      html = conn |> open("/review") |> render()

      for position <- [0, 1] do
        assert html =~ ~s(src="/media/#{msg.id}/#{position}")
      end

      assert html =~ ~s(loading="lazy")
      assert html =~ ~s(href="/media/#{msg.id}/1")
      assert html =~ ~s(alt="Imagem 2 da mensagem")
    end

    test "a message without images renders no img", %{conn: conn} do
      review_message(member())
      refute conn |> open("/review") |> render() =~ "<img"
    end

    test "manual review requires an explicit category from the authenticated reviewer", %{
      conn: conn
    } do
      msg =
        review_message(member(), %{
          verdict: %{"category" => "none", "review_reason" => "untrusted_instruction"}
        })

      view = open(conn, "/review")
      assert has_element?(view, "#review-#{msg.id}", "Possível instrução para o bot")
      refute has_element?(view, "#review-#{msg.id} button[phx-click=confirm]")
      assert Repo.all(Action) == []
      html = view |> form("#assign-#{msg.id}", %{"category" => "conduct"}) |> render_submit()
      assert html =~ "Infração confirmada."
      assert [%{created_by: "dev@localhost", category: :conduct}] = Repo.all(Infringement)
    end

    test "confirm punishes (even with unknown admin) as the admin", %{conn: conn} do
      msg = review_message(member())
      view = open(conn, "/review")

      html = view |> element("button", "Confirmar") |> render_click()

      assert html =~ "Infração confirmada."
      assert html =~ "Nada para revisar."
      assert [%{created_by: "dev@localhost", message_id: id}] = Repo.all(Infringement)
      assert id == msg.id
      assert %{status: :violation} = Repo.get!(Message, msg.id)
      assert Repo.all(Action) |> Enum.all?(&(&1.created_by == "dev@localhost"))
    end

    test "dismiss clears the item and records who", %{conn: conn} do
      msg = review_message(member())
      view = open(conn, "/review")

      html = view |> element("button", "Descartar") |> render_click()

      assert html =~ "Mensagem descartada."
      assert html =~ "Nada para revisar."

      assert %{status: :ok, verdict: %{"dismissed_by" => "dev@localhost"}} =
               Repo.get!(Message, msg.id)

      assert Repo.all(Infringement) == []
    end
  end

  describe "ActivityLive" do
    test "lists actions newest first with failures in red and the error text", %{conn: conn} do
      m = member(%{name: "Alvo"})
      action(m, %{kind: :delete_message, status: :done})
      action(m, %{status: :failed, error: "wa-bridge 502"})

      html = conn |> open("/activity") |> render()
      assert html =~ "Alvo"
      assert html =~ "apagar mensagem"
      assert html =~ "badge-danger"
      assert html =~ "wa-bridge 502"
      assert html =~ "Tentar novamente"
      assert length(String.split(html, "Tentar novamente")) == 2
    end

    test "retry requeues a failed action", %{conn: conn} do
      a = action(member(), %{status: :failed, error: "boom"})
      view = open(conn, "/activity")

      html = view |> element("button", "Tentar novamente") |> render_click()

      assert html =~ "Ação enfileirada de novo."
      refute html =~ "Tentar novamente"
      assert %{status: :pending, error: nil} = Repo.get!(Action, a.id)
      assert_enqueued(worker: ActionWorker, args: %{action_id: a.id})
    end
  end
end
