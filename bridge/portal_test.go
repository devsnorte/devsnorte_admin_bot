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

func TestPortalOnlyAcceptsPrivateCommands(t *testing.T) {
	e := &events.Message{Message: &waE2E.Message{Conversation: proto.String("/infracoes")}}
	e.Info.Sender = types.NewJID("123", types.DefaultUserServer)
	e.Info.Chat = e.Info.Sender
	if !portalCommand(e) {
		t.Fatal("ignored private command")
	}
	e.Info.IsGroup = true
	if portalCommand(e) {
		t.Fatal("accepted group command")
	}
	e.Info.IsGroup = false
	e.Info.IsFromMe = true
	if portalCommand(e) {
		t.Fatal("accepted own command")
	}
	e.Info.IsFromMe = false
	e.Info.Chat = types.NewJID("123", types.GroupServer)
	if portalCommand(e) {
		t.Fatal("accepted unrelated chat")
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
