package main

import (
	"fmt"
	"strings"

	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/types"
)

// extract classifies a message and returns its text (nil when empty).
func extract(m *waE2E.Message) (kind string, text *string) {
	nonEmpty := func(s string) *string {
		if s == "" {
			return nil
		}
		return &s
	}
	switch {
	case m.GetConversation() != "":
		return "text", nonEmpty(m.GetConversation())
	case m.GetExtendedTextMessage() != nil:
		return "text", nonEmpty(m.GetExtendedTextMessage().GetText())
	case m.GetImageMessage() != nil:
		return "image", nonEmpty(m.GetImageMessage().GetCaption())
	case m.GetStickerMessage() != nil:
		return "sticker", nil
	default:
		return "other", nil
	}
}

// senderPhone derives the sender's phone number, or nil when only a LID is known.
func senderPhone(sender, alt types.JID) *string {
	if alt.Server == types.DefaultUserServer && alt.User != "" {
		return &alt.User
	}
	if sender.Server == types.DefaultUserServer && sender.User != "" {
		return &sender.User
	}
	return nil
}

// parseWatchGroups parses the comma-separated WATCH_GROUPS value.
func parseWatchGroups(s string) (map[types.JID]bool, error) {
	out := map[types.JID]bool{}
	for _, part := range strings.Split(s, ",") {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		jid, err := types.ParseJID(part)
		if err != nil || jid.Server != types.GroupServer || jid.User == "" {
			return nil, fmt.Errorf("invalid group JID %q", part)
		}
		out[jid] = true
	}
	if len(out) == 0 {
		return nil, fmt.Errorf("no group JIDs given")
	}
	return out, nil
}
