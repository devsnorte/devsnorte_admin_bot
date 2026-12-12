package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"sync"
	"time"

	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/types"
)

const (
	maxBodyBytes  = 64 << 10
	actionTimeout = 30 * time.Second
)

// actions is the whatsmeow surface the API needs (an interface only for tests).
type actions interface {
	Delete(ctx context.Context, group, sender types.JID, id string) error
	Remove(ctx context.Context, group, jid types.JID) error
	Warn(ctx context.Context, group, recipient types.JID, sourceID, text string) error
	PostRanking(ctx context.Context, group types.JID, day, text string) error
}

type waActions struct{ c *whatsmeow.Client }

func (a waActions) Delete(ctx context.Context, group, sender types.JID, id string) error {
	_, err := a.c.SendMessage(ctx, group, a.c.BuildRevoke(group, sender, id))
	return err
}

func (a waActions) Remove(ctx context.Context, group, jid types.JID) error {
	res, err := a.c.UpdateGroupParticipants(ctx, group, []types.JID{jid}, whatsmeow.ParticipantChangeRemove)
	if err != nil {
		return err
	}
	for _, p := range res {
		if p.Error != 0 {
			return fmt.Errorf("remove %s failed with code %d", p.JID, p.Error)
		}
	}
	return nil
}

type apiServer struct {
	store    *deliveryStore
	previous string
	secret   string
	watch    map[types.JID]bool
	acts     actions
	health   func() (connected, loggedIn bool)
	now      func() time.Time
	// replays must be non-nil.
	replays *replayCache
}

// replayCache remembers signatures that already passed verification so a
// captured request cannot be re-sent inside the timestamp window.
type replayCache struct {
	mu   sync.Mutex
	sigs map[string]time.Time // signature -> expiry
}

func newReplayCache() *replayCache { return &replayCache{sigs: map[string]time.Time{}} }

// seen records sig and reports whether it was already present (unexpired).
// An accepted timestamp can be up to maxClockSkew in the future and stays valid
// for maxClockSkew after that, so entries live 2*maxClockSkew.
func (c *replayCache) seen(sig string, now time.Time) bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	for k, exp := range c.sigs {
		if !exp.After(now) {
			delete(c.sigs, k)
		}
	}
	if _, dup := c.sigs[sig]; dup {
		return true
	}
	c.sigs[sig] = now.Add(2 * maxClockSkew)
	return false
}

func (s *apiServer) routes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/health", s.handleHealth)
	mux.HandleFunc("/actions/delete", s.handleDelete)
	mux.HandleFunc("/actions/remove", s.handleRemove)
	mux.HandleFunc("/actions/warn", s.handleWarn)
	mux.HandleFunc("/actions/ranking", s.handleRanking)
	return mux
}

func (s *apiServer) handleHealth(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet {
		writeJSON(w, http.StatusMethodNotAllowed, map[string]any{"error": "method not allowed"})
		return
	}
	c, l := s.health()
	if s.store == nil {
		writeJSON(w, http.StatusOK, map[string]bool{"connected": c, "logged_in": l})
		return
	}
	var pending, dead, uncertain int
	err := s.store.QueryRow("SELECT (SELECT count(*) FROM outbox WHERE dead=0),(SELECT count(*) FROM outbox WHERE dead=1),(SELECT count(*) FROM effects WHERE status='executing')").Scan(&pending, &dead, &uncertain)
	if err != nil {
		writeJSON(w, 503, map[string]bool{"ok": false})
		return
	}
	writeJSON(w, 200, map[string]any{"connected": c, "logged_in": l, "outbox": pending, "dead": dead, "uncertain": uncertain})
}

func (s *apiServer) handleDelete(w http.ResponseWriter, r *http.Request) {
	var req struct {
		GroupJID  string `json:"group_jid"`
		SenderJID string `json:"sender_jid"`
		MessageID string `json:"message_id"`
	}
	if !s.readSigned(w, r, &req) {
		return
	}
	group, ok := s.watchedGroup(w, req.GroupJID)
	if !ok {
		return
	}
	sender, err := types.ParseJID(req.SenderJID)
	if err != nil || sender.IsEmpty() || req.MessageID == "" {
		writeJSON(w, http.StatusBadRequest, map[string]any{"error": "invalid sender_jid or message_id"})
		return
	}
	s.run(w, r, func(ctx context.Context) error { return s.acts.Delete(ctx, group, sender.ToNonAD(), req.MessageID) })
}

func (s *apiServer) handleRemove(w http.ResponseWriter, r *http.Request) {
	var req struct {
		GroupJID string `json:"group_jid"`
		JID      string `json:"jid"`
	}
	if !s.readSigned(w, r, &req) {
		return
	}
	group, ok := s.watchedGroup(w, req.GroupJID)
	if !ok {
		return
	}
	jid, err := types.ParseJID(req.JID)
	if err != nil || jid.IsEmpty() {
		writeJSON(w, http.StatusBadRequest, map[string]any{"error": "invalid jid"})
		return
	}
	s.run(w, r, func(ctx context.Context) error { return s.acts.Remove(ctx, group, jid.ToNonAD()) })
}

// readSigned enforces POST, size limit, HMAC and JSON decoding. It writes the
// error response itself and returns false on failure.
func (s *apiServer) readSigned(w http.ResponseWriter, r *http.Request, dst any) bool {
	if r.Method != http.MethodPost {
		writeJSON(w, http.StatusMethodNotAllowed, map[string]any{"error": "method not allowed"})
		return false
	}
	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxBodyBytes))
	if err != nil {
		var tooBig *http.MaxBytesError
		if errors.As(err, &tooBig) {
			writeJSON(w, http.StatusRequestEntityTooLarge, map[string]any{"error": "body too large"})
		} else {
			writeJSON(w, http.StatusBadRequest, map[string]any{"error": "unreadable body"})
		}
		return false
	}
	if !s.verifyCommand(r, body) {
		writeJSON(w, http.StatusUnauthorized, map[string]any{"error": "unauthorized"})
		return false
	}
	if err := json.Unmarshal(body, dst); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]any{"error": "invalid json"})
		return false
	}
	return true
}

func (s *apiServer) watchedGroup(w http.ResponseWriter, raw string) (types.JID, bool) {
	g, err := types.ParseJID(raw)
	if err != nil || !s.watch[g] {
		writeJSON(w, http.StatusBadRequest, map[string]any{"error": "group not watched"})
		return types.JID{}, false
	}
	return g, true
}

func (s *apiServer) run(w http.ResponseWriter, r *http.Request, fn func(context.Context) error) {
	ctx, cancel := context.WithTimeout(r.Context(), actionTimeout)
	defer cancel()
	state, err := s.reserve(r)
	if err != nil || state == "executing" {
		writeJSON(w, 409, map[string]string{"error": "check_delivery"})
		return
	}
	if state == "done" {
		writeJSON(w, 200, map[string]bool{"ok": true})
		return
	}
	id := r.Header.Get("Idempotency-Key")
	if err := fn(ctx); err != nil {
		if s.store != nil && ctx.Err() == nil {
			if _, e := s.store.Exec("DELETE FROM effects WHERE id=?", id); e != nil {
				log.Print("effect release failed")
			}
		}
		if errors.Is(err, errWarningRecipient) {
			writeJSON(w, http.StatusConflict, map[string]any{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusBadGateway, map[string]any{"ok": false, "error": err.Error()})
		return
	}
	if s.store != nil {
		if _, err = s.store.Exec("UPDATE effects SET status='done' WHERE id=?", id); err != nil {
			writeJSON(w, 503, map[string]bool{"ok": false})
			return
		}
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("content-type", "application/json")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(v)
}
