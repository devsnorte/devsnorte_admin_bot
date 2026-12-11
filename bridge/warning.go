package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"net/http"
	"strings"

	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/types"
	"google.golang.org/protobuf/proto"
)

var errWarningRecipient = errors.New("ineligible_recipient")

func (s *apiServer) handleWarn(w http.ResponseWriter, r *http.Request) {
	var req struct {
		GroupJID  string `json:"group_jid"`
		JID       string `json:"jid"`
		MessageID string `json:"message_id"`
		Text      string `json:"text"`
	}
	if !s.readSigned(w, r, &req) {
		return
	}
	group, ok := s.watchedGroup(w, req.GroupJID)
	if !ok {
		return
	}
	jid, err := types.ParseJID(req.JID)
	if err != nil || jid.User == "" || (jid.Server != types.DefaultUserServer && jid.Server != types.HiddenUserServer) ||
		strings.TrimSpace(req.MessageID) == "" || strings.TrimSpace(req.Text) == "" || len(req.Text) > 2048 {
		writeJSON(w, http.StatusBadRequest, map[string]any{"error": "invalid private warning"})
		return
	}
	s.run(w, r, func(ctx context.Context) error {
		return s.acts.Warn(ctx, group, jid.ToNonAD(), req.MessageID, req.Text)
	})
}

// Resolve membership at delivery time, including the alternate phone/LID identities.
func warningRecipient(info *types.GroupInfo, jid types.JID) bool {
	for _, p := range info.Participants {
		if p.JID.ToNonAD() == jid || p.PhoneNumber.ToNonAD() == jid || p.LID.ToNonAD() == jid {
			return !p.IsAdmin && !p.IsSuperAdmin
		}
	}
	return false
}

func warningID(group, recipient types.JID, sourceID string) types.MessageID {
	// A retry after an ambiguous ACK must refer to the same outgoing WhatsApp message.
	hash := sha256.Sum256([]byte("devsnorte/strike-warning\x00" + group.String() + "\x00" + recipient.String() + "\x00" + sourceID))
	return whatsmeow.WebMessageIDPrefix + strings.ToUpper(hex.EncodeToString(hash[:9]))
}

func (a waActions) Warn(ctx context.Context, group, recipient types.JID, sourceID, text string) error {
	info, err := a.c.GetGroupInfo(ctx, group)
	if err != nil {
		return err
	}
	if !warningRecipient(info, recipient) {
		return errWarningRecipient
	}
	_, err = a.c.SendMessage(ctx, recipient, &waE2E.Message{Conversation: proto.String(text)},
		whatsmeow.SendRequestExtra{ID: warningID(group, recipient, sourceID)})
	return err
}
