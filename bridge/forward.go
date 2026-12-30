package main

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"log"
	"net/http"
	"strconv"
	"time"
)

const (
	maxAttempts = 10
	baseBackoff = time.Second
	maxBackoff  = 60 * time.Second
)

// inboundMessage is the Bridge -> Phoenix payload.
type inboundMessage struct {
	SenderAlt     string  `json:"sender_alt,omitempty"`
	ID            string  `json:"id"`
	GroupJID      string  `json:"group_jid"`
	SenderJID     string  `json:"sender_jid"`
	SenderPhone   *string `json:"sender_phone"`
	SenderName    string  `json:"sender_name"`
	SenderIsAdmin *bool   `json:"sender_is_admin"` // nil = unknown
	Kind          string  `json:"kind"`
	Text          *string `json:"text"`
	SentAt        string  `json:"sent_at"`
	Edited        bool    `json:"edited"`
	EditedAt      string  `json:"edited_at,omitempty"`
	// Media is set only for fresh image/sticker/GIF messages, never for edits: one item for a
	// static image, up to maxFrames stills for an animated one.
	Media []inboundMedia `json:"media,omitempty"`
}

type forwarder struct {
	url    string
	secret string
	http   *http.Client
	sleep  func(ctx context.Context, d time.Duration)
}

func newForwarder(phoenixURL, secret string) *forwarder {
	return &forwarder{
		url:    phoenixURL + "/bridge/messages",
		secret: secret,
		// Never follow redirects: a 3xx means the request hit the wrong thing (e.g. an https
		// redirect landing on a login page that answers 200) and must not look delivered.
		http: &http.Client{
			Timeout:       15 * time.Second,
			CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
		},
		sleep: func(ctx context.Context, d time.Duration) {
			select {
			case <-ctx.Done():
			case <-time.After(d):
			}
		},
	}
}

// send posts body with retries. 3xx and 4xx (except 408/429) are permanent and dropped.
func (f *forwarder) send(ctx context.Context, id string, body []byte) {
	backoff := baseBackoff
	for attempt := 1; attempt <= maxAttempts; attempt++ {
		status, err := f.post(ctx, body)
		switch {
		case err == nil && status/100 == 2:
			return
		case err == nil && status >= 300 && status < 400:
			log.Printf("forward %s: LOST: unexpected redirect status %d (misrouted PHOENIX_URL?), dropping", id, status)
			return
		case err == nil && status >= 400 && status < 500 && status != 408 && status != 429:
			log.Printf("forward %s: permanent failure status %d, dropping", id, status)
			return
		}
		if err != nil {
			log.Printf("forward %s: attempt %d/%d: %v", id, attempt, maxAttempts, err)
		} else {
			log.Printf("forward %s: attempt %d/%d: status %d", id, attempt, maxAttempts, status)
		}
		if attempt == maxAttempts || ctx.Err() != nil {
			break
		}
		f.sleep(ctx, backoff)
		if backoff *= 2; backoff > maxBackoff {
			backoff = maxBackoff
		}
	}
	log.Printf("forward %s: LOST after retries", id)
}

func (f *forwarder) post(ctx context.Context, body []byte) (int, error) {
	resp, err := f.request(ctx, body)
	if err != nil {
		return 0, err
	}
	defer resp.Body.Close()
	io.Copy(io.Discard, resp.Body)
	return resp.StatusCode, nil
}

func (f *forwarder) request(ctx context.Context, body []byte) (*http.Response, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, f.url, bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	ts := time.Now().Unix()
	req.Header.Set("content-type", "application/json")
	req.Header.Set(headerTimestamp, strconv.FormatInt(ts, 10))
	nonce := newNonce()
	req.Header.Set("X-Bridge-Nonce", nonce)
	req.Header.Set(headerSignature, sign(f.secret, ts, signedBody(req.URL.Path, nonce, "", body)))
	resp, err := f.http.Do(req)
	if err != nil {
		return nil, fmt.Errorf("transport: %w", err)
	}
	return resp, nil
}
