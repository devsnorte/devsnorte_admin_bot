package main

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base32"
	"encoding/hex"
	"encoding/json"
	"log"
	"maps"
	"strings"
	"time"

	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
	"google.golang.org/protobuf/proto"
)

func personal(j types.JID) bool {
	return j.User != "" && (j.Server == types.DefaultUserServer || j.Server == types.HiddenUserServer)
}

// portalPage is what the bot opens for a private command.
type portalPage struct{ title, url string }

type portalRequest struct {
	event *events.Message
	page  portalPage
}

// portalPages maps each private command to its page. A command without a URL stays off.
func portalPages(infractions, ranking string) map[string]portalPage {
	pages := map[string]portalPage{
		"/infracoes": {"Minhas infrações", strings.TrimSpace(infractions)},
		"/ranking":   {"Ranking", strings.TrimSpace(ranking)},
	}
	maps.DeleteFunc(pages, func(_ string, page portalPage) bool { return page.url == "" })
	return pages
}

// portalCommand returns the text of a private message to the bot, ready to look up in
// portalPages, or "" for anything else.
func portalCommand(e *events.Message) string {
	if e.Info.IsGroup || e.Info.IsFromMe || e.IsEdit || !personal(e.Info.Sender) || e.Info.Chat.ToNonAD() != e.Info.Sender.ToNonAD() {
		return ""
	}
	kind, text, ok := extract(e.Message)
	if !ok || kind != "text" || text == nil {
		return ""
	}
	return strings.ToLower(strings.TrimSpace(*text))
}

func (b *bridge) servePortal(client *whatsmeow.Client) {
	// Only this worker writes the cooldowns. Discard idle senders on each request.
	cooldown := make(map[types.JID]time.Time)
	for {
		select {
		case <-b.ctx.Done():
			return
		case r := <-b.portal:
			sender, alt := r.event.Info.Sender.ToNonAD(), r.event.Info.SenderAlt.ToNonAD()
			now := time.Now()
			for jid, until := range cooldown {
				if !until.After(now) {
					delete(cooldown, jid)
				}
			}
			if _, recent := cooldown[sender]; recent {
				continue
			}
			cooldown[sender] = now.Add(30 * time.Second)
			ctx, cancel := context.WithTimeout(b.ctx, 20*time.Second)
			if !personal(alt) {
				if sender.Server == types.DefaultUserServer {
					alt, _ = client.Store.LIDs.GetLIDForPN(ctx, sender)
				} else {
					alt, _ = client.Store.LIDs.GetPNForLID(ctx, sender)
				}
			}
			code, ok := b.registerCode(ctx, sender, alt)
			if ok {
				text := "Devs Norte · " + r.page.title + "\n" + r.page.url + "\n\nCódigo de uso único\n" + code + "\n\nVale por 5 minutos. Não compartilhe com ninguém."
				if _, err := client.SendMessage(ctx, sender, &waE2E.Message{Conversation: proto.String(text)}); err != nil {
					log.Print("portal: private reply failed")
				}
			} else {
				log.Print("portal: registration failed")
			}
			cancel()
		}
	}
}

func (b *bridge) registerCode(ctx context.Context, sender, alt types.JID) (string, bool) {
	var secret [10]byte
	rand.Read(secret[:])
	code := base32.StdEncoding.EncodeToString(secret[:])
	digest := sha256.Sum256([]byte(code))
	attrs := map[string]string{"kind": "portal_code", "jid": sender.String(), "code_hash": hex.EncodeToString(digest[:])}
	if personal(alt) && alt.Server != sender.Server {
		attrs["alternate"] = alt.ToNonAD().String()
	}
	body, _ := json.Marshal(attrs)
	status, err := b.fwd.post(ctx, body)
	return code, err == nil && status == 200
}
