package main

import (
	"context"
	"fmt"
	"strings"

	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/types"
)

// extract classifies a content-bearing message and returns its text (nil when
// empty). ok is false for messages with no moderatable content (sender key
// distribution only, protocol messages, reactions, poll updates, ...): WhatsApp
// delivers the SKDM part and the content part of one message id as separate
// events, so forwarding the former would shadow the latter in Phoenix.
func extract(m *waE2E.Message) (kind string, text *string, ok bool) {
	nonEmpty := func(s string) *string {
		if s == "" {
			return nil
		}
		return &s
	}
	switch {
	case m.GetGroupStatusMessage() != nil || m.GetGroupStatusMessageV2() != nil || m.GetGroupStatusMentionMessage() != nil ||
		m.GetImageMessage().GetContextInfo().GetIsGroupStatus() || m.GetVideoMessage().GetContextInfo().GetIsGroupStatus() ||
		m.GetExtendedTextMessage().GetContextInfo().GetIsGroupStatus() || m.GetAudioMessage().GetContextInfo().GetIsGroupStatus():
		return "group_status", nil, true
	case m.GetAudioStickerMessage().GetMessage() != nil || m.GetStickerMessage().GetAudioMessage() != nil:
		return "sound_sticker", nil, true
	case m.GetAudioMessage().GetPTT():
		return "voice_note", nil, true
	case m.GetAudioMessage() != nil:
		return "audio", nil, true
	case m.GetConversation() != "":
		return "text", nonEmpty(m.GetConversation()), true
	case m.GetExtendedTextMessage() != nil:
		return "text", nonEmpty(m.GetExtendedTextMessage().GetText()), true
	case m.GetImageMessage() != nil:
		return "image", nonEmpty(m.GetImageMessage().GetCaption()), true
	case m.GetStickerMessage() != nil:
		return "sticker", nil, true
	case m.GetVideoMessage() != nil:
		return "other", nonEmpty(m.GetVideoMessage().GetCaption()), true
	case strings.TrimSpace(m.GetDocumentMessage().GetCaption()) != "":
		return "other", nonEmpty(m.GetDocumentMessage().GetCaption()), true
	case strings.EqualFold(m.GetDocumentMessage().GetMimetype(), "application/pdf") ||
		strings.HasSuffix(strings.ToLower(m.GetDocumentMessage().GetFileName()), ".pdf"):
		return "pdf", nonEmpty(m.GetDocumentMessage().GetFileName()), true
	case m.GetDocumentMessage() != nil || m.GetPtvMessage() != nil || m.GetEventMessage() != nil ||
		m.GetContactMessage() != nil || m.GetContactsArrayMessage() != nil ||
		m.GetLocationMessage() != nil || m.GetLiveLocationMessage() != nil ||
		m.GetPollCreationMessage() != nil || m.GetPollCreationMessageV2() != nil ||
		m.GetPollCreationMessageV3() != nil || m.GetPollCreationMessageV4() != nil ||
		m.GetPollCreationMessageV5() != nil || m.GetPollCreationMessageV6() != nil:
		// A new post ends the sender's sticker sequence. No content is needed.
		return "other", nil, true
	default:
		return "", nil, false
	}
}

// senderPhone derives the sender's phone number, or nil when only a LID is known.
func senderPhone(sender, alt types.JID) *string {
	alt, sender = alt.ToNonAD(), sender.ToNonAD()
	if alt.Server == types.DefaultUserServer && alt.User != "" {
		return &alt.User
	}
	if sender.Server == types.DefaultUserServer && sender.User != "" {
		return &sender.User
	}
	return nil
}

// resolvePhone is senderPhone with a LID->phone store lookup as fallback.
func resolvePhone(ctx context.Context, sender, alt types.JID, pnForLID func(context.Context, types.JID) (types.JID, error)) *string {
	if p := senderPhone(sender, alt); p != nil {
		return p
	}
	sender = sender.ToNonAD()
	if sender.Server != types.HiddenUserServer || pnForLID == nil {
		return nil
	}
	pn, err := pnForLID(ctx, sender)
	if err != nil || pn.Server != types.DefaultUserServer || pn.User == "" {
		return nil
	}
	return &pn.User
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
