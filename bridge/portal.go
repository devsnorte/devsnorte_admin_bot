package main

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base32"
	"encoding/hex"
	"encoding/json"
	"io"
	"log"
	"maps"
	"net/url"
	"regexp"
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
	sender, alt types.JID
	page        portalPage
	explain     bool
}

// portalPages maps each private command to its page. A command without a URL stays off.
func portalPages(infractions, ranking string) map[string]portalPage {
	pages := map[string]portalPage{
		"/infracoes": {"Minhas infrações", strings.TrimSpace(infractions)},
		"/ranking":   {"Ranking", strings.TrimSpace(ranking)},
	}
	maps.DeleteFunc(pages, func(_ string, page portalPage) bool {
		u, err := url.Parse(page.url)
		return err != nil || u.Scheme != "https" || u.Hostname() == "" || u.User != nil ||
			strings.ContainsAny(page.url, " \t\r\n") || unsafeControl.MatchString(page.url)
	})
	return pages
}

// portalCommand returns the text of a private message to the bot, ready to look up in
// portalPages, or "" for anything else.
func portalCommand(e *events.Message) string {
	if e.Info.IsGroup || e.Info.IsFromMe || e.IsEdit || !personal(e.Info.Sender) || e.Info.Chat.ToNonAD() != e.Info.Sender.ToNonAD() {
		return ""
	}
	kind, text, ok := extract(e.Message)
	if !ok || kind != "text" || text == nil || len(*text) > 1024 || unsafeControl.MatchString(*text) {
		return ""
	}
	info := e.Message.GetExtendedTextMessage().GetContextInfo()
	if info.GetIsForwarded() || info.GetForwardingScore() > 0 {
		return ""
	}
	return strings.ToLower(strings.TrimSpace(*text))
}

var (
	unsafeControl = regexp.MustCompile(`[\x00-\x08\x0B\x0C\x0E-\x1F\x7F-\x{9F}\x{202A}-\x{202E}\x{2066}-\x{2069}]`)
	accents       = strings.NewReplacer("ç", "c", "ã", "a", "õ", "o", "á", "a", "ê", "e", "é", "e", "ú", "u")
	infraction    = regexp.MustCompile(`\b(infrac(ao|oes)|advertencias?|avisos?|punic(ao|oes)|strikes?|penalidades?|penalizad[oa]|punid[oa])\b`)
	why           = regexp.MustCompile(`\b(por *que|pq|motivos?|razao|qual|quais|saber|nao entendi|entender|explic\w*|duvida|engano|err(ou|o|ad[ao])|injust[ao]|contest\w*|revis(ao|ar))\b`)
	deleted       = regexp.MustCompile(`\b(apag|delet|remov|exclu)\w*\b`)
	messageWord   = regexp.MustCompile(`\b(mensage(m|ns)|msgs?)\b`)
	ruleQuestion  = regexp.MustCompile(`\b(qual (a )?regra (que )?(eu )?(quebrei|infringi|violei)|o ?que (eu )?fiz de errado)\b`)
)

// Recognize the question locally. Only the intent and WhatsApp identities leave the bridge.
func asksAboutInfraction(text string, e *events.Message) bool {
	if text == "" || strings.HasPrefix(text, "/") {
		return false
	}
	text = accents.Replace(text)
	if ruleQuestion.MatchString(text) {
		return true
	}
	if !why.MatchString(text) {
		return false
	}
	if infraction.MatchString(text) || (deleted.MatchString(text) && messageWord.MatchString(text)) {
		return true
	}
	// "Por quê?" is meaningful as a reply to a warning.
	quoted := e.Message.GetExtendedTextMessage().GetContextInfo().GetQuotedMessage()
	if len(quoted.GetConversation())+len(quoted.GetExtendedTextMessage().GetText()) > 2048 {
		return false
	}
	warning := quoted.GetConversation() + quoted.GetExtendedTextMessage().GetText()
	return infraction.MatchString(accents.Replace(strings.ToLower(warning)))
}

func (p portalPage) sendAccess(code, explanation string, send func(string) error) error {
	instructions := "Devs Norte · " + p.title + "\n" + p.url +
		"\n\nCole no site o código que vou mandar em seguida. Ele vale por 5 minutos e só pode ser usado uma vez. Não compartilhe com ninguém."
	if explanation != "" {
		instructions = explanation + "\n\n" + instructions
	}
	if err := send(instructions); err != nil {
		return err
	}
	return send(code)
}

func (b *bridge) servePortal(client *whatsmeow.Client) {
	// Only this worker writes the cooldowns. Discard idle senders on each request.
	cooldown := make(map[types.JID]time.Time)
	for {
		select {
		case <-b.ctx.Done():
			return
		case r := <-b.portal:
			sender, alt := r.sender, r.alt
			now := time.Now()
			for jid, until := range cooldown {
				if !until.After(now) {
					delete(cooldown, jid)
				}
			}
			if cooldown[sender].After(now) {
				continue
			}
			ctx, cancel := context.WithTimeout(b.ctx, 20*time.Second)
			if !personal(alt) {
				if sender.Server == types.DefaultUserServer {
					alt, _ = client.Store.LIDs.GetLIDForPN(ctx, sender)
				} else {
					alt, _ = client.Store.LIDs.GetPNForLID(ctx, sender)
				}
			}
			if !allowPortalRequest(cooldown, sender, alt, now) {
				cancel()
				continue
			}
			code, explanation, ok := b.registerCode(ctx, sender, alt, r.explain)
			if ok {
				err := r.page.sendAccess(code, explanation, func(text string) error {
					_, err := client.SendMessage(ctx, sender, &waE2E.Message{Conversation: proto.String(text)})
					return err
				})
				if err != nil {
					log.Print("portal: private reply failed")
				}
			} else {
				log.Print("portal: registration failed")
			}
			cancel()
		}
	}
}

func allowPortalRequest(cooldown map[types.JID]time.Time, sender, alt types.JID, now time.Time) bool {
	alt = alt.ToNonAD()
	if cooldown[sender].After(now) || cooldown[alt].After(now) {
		return false
	}
	cooldown[sender] = now.Add(30 * time.Second)
	if personal(alt) && alt.Server != sender.Server {
		cooldown[alt] = cooldown[sender]
	}
	return true
}

func (b *bridge) registerCode(ctx context.Context, sender, alt types.JID, explain bool) (string, string, bool) {
	var secret [10]byte
	rand.Read(secret[:])
	code := base32.StdEncoding.EncodeToString(secret[:])
	digest := sha256.Sum256([]byte(code))
	attrs := map[string]string{"kind": "portal_code", "jid": sender.String(), "code_hash": hex.EncodeToString(digest[:])}
	if personal(alt) && alt.Server != sender.Server {
		attrs["alternate"] = alt.ToNonAD().String()
	}
	if explain {
		attrs["intent"] = "explain"
	}
	body, _ := json.Marshal(attrs)
	resp, err := b.fwd.request(ctx, body)
	if err != nil {
		return "", "", false
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return "", "", false
	}
	var reply struct{ Explanation string }
	if explain {
		// Older Phoenix versions register the code but return an empty body.
		data, err := io.ReadAll(io.LimitReader(resp.Body, 4097))
		if err != nil || len(data) > 4096 || json.Unmarshal(data, &reply) != nil ||
			strings.TrimSpace(reply.Explanation) == "" || unsafeControl.MatchString(reply.Explanation) ||
			strings.Contains(reply.Explanation, "://") {
			reply.Explanation = "Oi! Você pode conferir o motivo em Minhas infrações e pedir uma revisão se eu tiver entendido algo errado."
		}
	}
	return code, reply.Explanation, true
}
