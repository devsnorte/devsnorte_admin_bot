package main

import (
	"context"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

func TestOutboxRestartAndQuarantine(t *testing.T) {
	path := filepath.Join(t.TempDir(), "delivery.db")
	d, err := openDelivery(path)
	if err != nil {
		t.Fatal(err)
	}
	for _, v := range []string{"one", "one", "two"} {
		if err := d.enqueue([]byte(v)); err != nil {
			t.Fatal(err)
		}
	}
	d.Close()
	d, err = openDelivery(path)
	if err != nil {
		t.Fatal(err)
	}
	defer d.Close()
	i := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		i++
		if i == 1 {
			w.WriteHeader(422)
		}
	}))
	defer server.Close()
	f := newForwarder(server.URL, "test")
	for range 2 {
		if _, err := d.deliver(context.Background(), f); err != nil {
			t.Fatal(err)
		}
	}
	var total, dead int
	if err := d.QueryRow("select count(*),sum(dead) from outbox").Scan(&total, &dead); err != nil || total != 1 || dead != 1 || i != 2 {
		t.Fatal(err, total, dead, i)
	}
}

func TestSignedCommandIdempotency(t *testing.T) {
	d, err := openDelivery(filepath.Join(t.TempDir(), "delivery.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer d.Close()
	acts := &fakeActs{}
	api := newAPI(acts)
	api.store = d
	h := api.routes()
	send := func(nonce, path string) int {
		body := `{"group_jid":"120363@g.us","sender_jid":"111@lid","message_id":"ABC"}`
		key := strings.Repeat("d", 64)
		req := httptest.NewRequest("POST", path, strings.NewReader(body))
		req.Header.Set(headerTimestamp, strconv.FormatInt(now.Unix(), 10))
		req.Header.Set("X-Bridge-Nonce", nonce)
		req.Header.Set("Idempotency-Key", key)
		req.Header.Set(headerSignature, sign(api.secret, now.Unix(), signedBody("/actions/delete", nonce, key, []byte(body))))
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, req)
		return rec.Code
	}
	nonce := newNonce()
	if send(nonce, "/actions/remove") != 401 || send(nonce, "/actions/delete") != 200 || send(nonce, "/actions/delete") != 401 || send(newNonce(), "/actions/delete") != 200 || acts.deletes != 1 {
		t.Fatal("unexpected delivery or replay")
	}
}
