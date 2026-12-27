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
			if r.page != want {
				t.Errorf("%q opened %+v, want %+v", text, r.page, want)
			}
			const code = "ABCDEF234567GHIJ"
			var messages []string
			err := r.page.sendAccess(code, func(message string) error {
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
	err := (portalPage{}).sendAccess("ABCDEF234567GHIJ", func(string) error {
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
	code, ok := b.registerCode(context.Background(), types.NewJID("123", types.DefaultUserServer), types.NewJID("456", types.HiddenUserServer))
	if !ok || len(code) != 16 {
		t.Fatal("registration failed")
	}
	raw := <-payload
	var attrs map[string]string
	digest := sha256.Sum256([]byte(code))
	if json.Unmarshal([]byte(raw), &attrs) != nil || strings.Contains(raw, code) || attrs["code_hash"] != hex.EncodeToString(digest[:]) || attrs["alternate"] != "456@lid" || attrs["jid"] != "123@s.whatsapp.net" || attrs["kind"] != "portal_code" {
		t.Fatal("invalid portal registration")
	}
}
