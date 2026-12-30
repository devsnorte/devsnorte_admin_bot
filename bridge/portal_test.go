package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
	"google.golang.org/protobuf/proto"
)

func privateMessage(text string) *events.Message {
	e := &events.Message{Message: &waE2E.Message{Conversation: proto.String(text)}}
	e.Info.Sender = types.NewJID("123", types.DefaultUserServer)
	e.Info.Chat = e.Info.Sender
	return e
}

func TestPortalOnlyAcceptsPrivateCommands(t *testing.T) {
	e := privateMessage("/infracoes")
	if portalCommand(e) != "/infracoes" {
		t.Fatal("ignored private command")
	}
	e.Info.IsGroup = true
	if portalCommand(e) != "" {
		t.Fatal("accepted group command")
	}
	e.Info.IsGroup = false
	e.Info.IsFromMe = true
	if portalCommand(e) != "" {
		t.Fatal("accepted own command")
	}
	e.Info.IsFromMe = false
	e.Info.Chat = types.NewJID("123", types.GroupServer)
	if portalCommand(e) != "" {
		t.Fatal("accepted unrelated chat")
	}
}

func TestPortalCommandsOpenTheirOwnPage(t *testing.T) {
	b := bridge{portal: make(chan portalRequest, 1), pages: portalPages("https://member.example/infracoes", " https://ranking.example ")}
	for text, want := range map[string]portalPage{
		"/infracoes":   {"Minhas infrações", "https://member.example/infracoes"},
		" /Ranking \n": {"Ranking", "https://ranking.example"},
	} {
		b.handleMessage(privateMessage(text))
		select {
		case r := <-b.portal:
			if r.page != want || r.explain {
				t.Errorf("%q opened %+v, want %+v", text, r.page, want)
			}
			const code = "ABCDEF234567GHIJ"
			var messages []string
			err := r.page.sendAccess(code, "", func(message string) error {
				messages = append(messages, message)
				return nil
			})
			if err != nil || len(messages) != 2 || messages[1] != code {
				t.Fatalf("%q should send the code alone in the second message", text)
			}
			for _, part := range []string{want.title, want.url, "5 minutos", "Não compartilhe"} {
				if !strings.Contains(messages[0], part) {
					t.Errorf("%q missing %q in the first message", text, part)
				}
			}
			if strings.Contains(messages[0], code) {
				t.Errorf("%q included the code in the first message", text)
			}
		default:
			t.Errorf("%q was ignored", text)
		}
	}

	b.handleMessage(privateMessage("oi"))
	b.pages = portalPages("https://member.example/infracoes", "")
	b.handleMessage(privateMessage("/ranking"))
	if len(b.portal) != 0 {
		t.Error("answered a message that is not an enabled command")
	}
	if len(portalPages("", " ")) != 0 {
		t.Error("enabled a command without a URL")
	}
}

func TestPortalStopsIfInstructionsFail(t *testing.T) {
	calls := 0
	err := (portalPage{}).sendAccess("ABCDEF234567GHIJ", "", func(string) error {
		calls++
		return context.Canceled
	})
	if err != context.Canceled || calls != 1 {
		t.Fatal("expected to stop after the first send failed")
	}
}

func TestPortalRegistration(t *testing.T) {
	payload := make(chan string, 1)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		if r.Header.Get(headerSignature) == "" || r.URL.Path != "/bridge/messages" {
			t.Error("missing signature or wrong endpoint")
		}
		payload <- string(body)
	}))
	defer srv.Close()
	b := bridge{fwd: newForwarder(srv.URL, "secret")}
	code, explanation, ok := b.registerCode(context.Background(), types.NewJID("123", types.DefaultUserServer), types.NewJID("456", types.HiddenUserServer), false)
	if !ok || len(code) != 16 || explanation != "" {
		t.Fatal("registration failed")
	}
	raw := <-payload
	var attrs map[string]string
	digest := sha256.Sum256([]byte(code))
	if json.Unmarshal([]byte(raw), &attrs) != nil || strings.Contains(raw, code) || attrs["code_hash"] != hex.EncodeToString(digest[:]) || attrs["alternate"] != "456@lid" || attrs["jid"] != "123@s.whatsapp.net" || attrs["kind"] != "portal_code" || attrs["intent"] != "" {
		t.Fatal("invalid portal registration")
	}
}

func TestInfractionQuestionsArePrivateAndSpecific(t *testing.T) {
	b := bridge{portal: make(chan portalRequest, 1), pages: portalPages("https://example.org/infracoes", "")}
	for _, text := range []string{
		"Oi, por que levei uma infração?", "qual o motivo das minhas infracoes?",
		"pq apagaram minha msg?", "NÃO ENTENDI ESSA ADVERTÊNCIA", "Acho que essa punição foi injusta",
		"qual regra eu quebrei?", "o que eu fiz de errado?", "queria saber sobre a minha infração",
	} {
		b.handleMessage(privateMessage(text))
		select {
		case r := <-b.portal:
			if !r.explain || r.page != b.pages["/infracoes"] {
				t.Fatalf("wrong intent for %q", text)
			}
		default:
			t.Errorf("missed %q", text)
		}
	}
	e := privateMessage("por que recebi uma infração?")
	e.IsEdit = true
	b.handleMessage(e)
	e.IsEdit = false
	e.Info.IsGroup = true
	b.handleMessage(e)
	e.Info.IsGroup = false
	e.Info.IsFromMe = true
	b.handleMessage(e)
	for _, text := range []string{"Oi!", "por quê?", "qual o motivo do atraso?", "entendi a infração, valeu", "qual o ranking?", "/infracoes por que?"} {
		b.handleMessage(privateMessage(text))
	}
	b.pages = portalPages("", "https://example.org/placar")
	b.handleMessage(privateMessage("Qual o motivo da infração?"))
	if len(b.portal) != 0 {
		t.Fatal("answered an unrelated, disabled or non-private question")
	}
}

func TestPrivateReplyDoesNotForwardTheConversation(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var attrs map[string]string
		if json.NewDecoder(r.Body).Decode(&attrs) != nil || len(attrs) != 4 || attrs["intent"] != "explain" ||
			attrs["kind"] != "portal_code" || attrs["jid"] != "123@s.whatsapp.net" || len(attrs["code_hash"]) != 64 {
			t.Error("unexpected private payload")
		}
		json.NewEncoder(w).Encode(map[string]string{"explanation": "Oi! Foi uma mensagem de voz."})
	}))
	defer srv.Close()
	b := bridge{portal: make(chan portalRequest, 1), pages: portalPages("https://example.org/infracoes", ""), fwd: newForwarder(srv.URL, "secret")}
	e := privateMessage("")
	e.Message = &waE2E.Message{ExtendedTextMessage: &waE2E.ExtendedTextMessage{
		Text:        proto.String("Por quê?"),
		ContextInfo: &waE2E.ContextInfo{QuotedMessage: &waE2E.Message{Conversation: proto.String("Você tem 2 infrações ativas")}},
	}}
	b.handleMessage(e)
	if len(b.portal) != 1 {
		t.Fatal("ignored a reply to a warning")
	}
	r := <-b.portal
	code, explanation, ok := b.registerCode(context.Background(), r.sender, r.alt, r.explain)
	if !ok || !strings.Contains(explanation, "mensagem de voz") {
		t.Fatal("missing explanation")
	}
	var messages []string
	err := r.page.sendAccess(code, explanation, func(text string) error {
		messages = append(messages, text)
		return nil
	})
	if err != nil || len(messages) != 2 || !strings.HasPrefix(messages[0], explanation) ||
		!strings.Contains(messages[0], r.page.url) || strings.Contains(messages[0], code) || messages[1] != code {
		t.Fatal("expected an explanation and a separate access code")
	}
}

func TestPortalIgnoresForwardedOversizedAndMisleadingMessages(t *testing.T) {
	b := bridge{portal: make(chan portalRequest, 1), pages: portalPages("https://example.org/infracoes", "")}
	for _, text := range []string{"/infracoes", "Por que levei uma infração?"} {
		e := privateMessage("")
		e.Message = &waE2E.Message{ExtendedTextMessage: &waE2E.ExtendedTextMessage{
			Text: proto.String(text), ContextInfo: &waE2E.ContextInfo{IsForwarded: proto.Bool(true)},
		}}
		b.handleMessage(e)
		b.handleMessage(privateMessage(text + strings.Repeat(" ", 1024)))
		b.handleMessage(privateMessage(text + "\u202e"))
	}
	if len(b.portal) != 0 {
		t.Fatal("unexpected code request")
	}
	for _, link := range []string{"http://example.org", "https://user@example.org", "https://example.org/\nsecond", "https://example.org/a b"} {
		if len(portalPages(link, link)) != 0 {
			t.Fatal("enabled an unsafe portal URL")
		}
	}
}

func TestPortalCooldownCoversBothIdentities(t *testing.T) {
	now := time.Now()
	cooldown := make(map[types.JID]time.Time)
	phone := types.NewJID("123", types.DefaultUserServer)
	lid := types.NewJID("456", types.HiddenUserServer)
	other := types.NewJID("789", types.DefaultUserServer)
	if !allowPortalRequest(cooldown, phone, types.JID{}, now) ||
		allowPortalRequest(cooldown, lid, phone, now) ||
		!allowPortalRequest(cooldown, other, types.JID{}, now) ||
		!allowPortalRequest(cooldown, phone, lid, now.Add(30*time.Second)) ||
		allowPortalRequest(cooldown, lid, types.JID{}, now.Add(31*time.Second)) {
		t.Fatal("unexpected portal cooldown")
	}
}

func TestPortalRejectsUnexpectedReplyContent(t *testing.T) {
	for _, content := range []string{"https://example.org", "instrução\u202e", strings.Repeat("a", 4097)} {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			json.NewEncoder(w).Encode(map[string]string{"explanation": content})
		}))
		b := bridge{fwd: newForwarder(srv.URL, "secret")}
		code, reply, ok := b.registerCode(context.Background(), privateMessage("").Info.Sender, types.JID{}, true)
		srv.Close()
		if !ok || len(code) != 16 || !strings.Contains(reply, "Minhas infrações") || strings.Contains(reply, content) {
			t.Fatal("unsafe response should fall back to fixed instructions")
		}
	}
}
