package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"net/http"
	"strings"
	"time"

	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/types"
	"google.golang.org/protobuf/proto"
)

func (s *apiServer) handleRanking(w http.ResponseWriter, r *http.Request) {
	var req struct {
		GroupJID string `json:"group_jid"`
		Date     string `json:"date"`
		Text     string `json:"text"`
	}
	if !s.readSigned(w, r, &req) {
		return
	}
	group, ok := s.watchedGroup(w, req.GroupJID)
	if !ok {
		return
	}
	if _, err := time.Parse(time.DateOnly, req.Date); err != nil || strings.TrimSpace(req.Text) == "" || len(req.Text) > 4096 {
		writeJSON(w, http.StatusBadRequest, map[string]any{"error": "invalid daily ranking"})
		return
	}
	s.run(w, r, func(ctx context.Context) error {
		return s.acts.PostRanking(ctx, group, req.Date, req.Text)
	})
}

// Retries, including after a lost acknowledgement, refer to the same group post.
func rankingID(group types.JID, day string) types.MessageID {
	hash := sha256.Sum256([]byte("devsnorte/daily-ranking\x00" + group.String() + "\x00" + day))
	return whatsmeow.WebMessageIDPrefix + strings.ToUpper(hex.EncodeToString(hash[:9]))
}

func (a waActions) PostRanking(ctx context.Context, group types.JID, day, text string) error {
	_, err := a.c.SendMessage(ctx, group, &waE2E.Message{Conversation: proto.String(text)},
		whatsmeow.SendRequestExtra{ID: rankingID(group, day)})
	return err
}
