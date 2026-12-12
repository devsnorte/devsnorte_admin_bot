package main

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"database/sql"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"log"
	"net/http"
	"os"
	"strings"
	"time"
)

type deliveryStore struct{ *sql.DB }

func openDelivery(path string) (*deliveryStore, error) {
	db, err := sql.Open("sqlite3", "file:"+path+"?_busy_timeout=5000&_journal_mode=WAL&_synchronous=FULL&_secure_delete=on")
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	if _, err = db.Exec(`CREATE TABLE IF NOT EXISTS outbox (seq INTEGER PRIMARY KEY, body BLOB NOT NULL, digest TEXT UNIQUE NOT NULL, attempts INTEGER DEFAULT 0, due INTEGER NOT NULL, created INTEGER NOT NULL, dead INTEGER DEFAULT 0);
 CREATE TABLE IF NOT EXISTS received (id TEXT PRIMARY KEY, expires INTEGER NOT NULL);
 CREATE TABLE IF NOT EXISTS effects (id TEXT PRIMARY KEY, status TEXT NOT NULL, created INTEGER NOT NULL);`); err != nil {
		db.Close()
		return nil, err
	}
	if err = os.Chmod(path, 0600); err != nil {
		db.Close()
		return nil, err
	}
	return &deliveryStore{db}, nil
}

func (d *deliveryStore) enqueue(body []byte) error {
	now := time.Now().Unix()
	digest := sha256.Sum256(body)
	_, err := d.Exec("INSERT INTO outbox(body,digest,due,created) VALUES(?,?,?,?) ON CONFLICT(digest) DO NOTHING", body, hex.EncodeToString(digest[:]), now, now)
	return err
}

func (d *deliveryStore) deliver(ctx context.Context, f *forwarder) (bool, error) {
	var seq, due int64
	var n int
	var body []byte
	err := d.QueryRowContext(ctx, "SELECT seq,due,attempts,body FROM outbox WHERE dead=0 ORDER BY seq LIMIT 1").Scan(&seq, &due, &n, &body)
	if errors.Is(err, sql.ErrNoRows) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	if due > time.Now().Unix() {
		return false, nil
	}
	status, err := f.post(ctx, body)
	if ctx.Err() != nil {
		return false, ctx.Err()
	}
	if err == nil && status/100 == 2 {
		_, err = d.Exec("DELETE FROM outbox WHERE seq=?", seq)
		return true, err
	}
	dead := n+1 >= maxAttempts || (err == nil && status >= 300 && status < 500 && status != 408 && status != 429 && status != 401)
	if dead {
		log.Printf("outbox: delivery %d quarantined, status=%d", seq, status)
	}
	_, err = d.Exec("UPDATE outbox SET attempts=attempts+1,dead=?,due=? WHERE seq=?", dead, time.Now().Unix()+int64(min(60, 1<<min(n, 6))), seq)
	return dead, err
}

func (d *deliveryStore) run(ctx context.Context, f *forwarder) {
	ticker := time.NewTicker(time.Second)
	defer ticker.Stop()
	var next time.Time
	for ctx.Err() == nil {
		if time.Now().After(next) {
			now := time.Now().Unix()
			if _, err := d.Exec("DELETE FROM received WHERE expires<?; DELETE FROM effects WHERE status='done' AND created<?", now, now-180*86400); err != nil {
				log.Print("delivery cleanup failed")
			}
			next = time.Now().Add(time.Minute)
		}
		more, err := d.deliver(ctx, f)
		if err != nil {
			log.Print("delivery worker interrupted")
		}
		if !more || err != nil {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
			}
		}
	}
}

func newNonce() string {
	var b [16]byte
	rand.Read(b[:])
	return hex.EncodeToString(b[:])
}

func signedBody(path, nonce, key string, body []byte) []byte {
	return append([]byte("v2\nPOST\n"+path+"\n"+nonce+"\n"+key+"\n"), body...)
}

func (s *apiServer) verifyCommand(r *http.Request, body []byte) bool {
	ts, sig := r.Header.Get(headerTimestamp), r.Header.Get(headerSignature)
	if s.store == nil {
		return verify(s.secret, ts, sig, body, s.now()) == nil && !s.replays.seen(strings.ToLower(sig), s.now())
	}
	nonce, key := r.Header.Get("X-Bridge-Nonce"), r.Header.Get("Idempotency-Key")
	if len(nonce) != 32 || len(key) != 64 {
		return false
	}
	payload := signedBody(r.URL.Path, nonce, key, body)
	if verify(s.secret, ts, sig, payload, s.now()) != nil && verify(s.previous, ts, sig, payload, s.now()) != nil {
		return false
	}
	res, err := s.store.Exec("INSERT OR IGNORE INTO received VALUES (?,?)", nonce, s.now().Unix()+601)
	if err != nil {
		return false
	}
	n, err := res.RowsAffected()
	return err == nil && n == 1
}

func (s *apiServer) reserve(r *http.Request) (string, error) {
	if s.store == nil {
		return "new", nil
	}
	id := r.Header.Get("Idempotency-Key")
	res, err := s.store.Exec("INSERT OR IGNORE INTO effects VALUES (?,'executing',?)", id, s.now().Unix())
	if err != nil {
		return "", err
	}
	n, err := res.RowsAffected()
	if err != nil || n == 1 {
		return "new", err
	}
	var state string
	err = s.store.QueryRow("SELECT status FROM effects WHERE id=?", id).Scan(&state)
	return state, err
}

func configureTLS(f *forwarder, s *http.Server) error {
	ca, err := base64.StdEncoding.DecodeString(os.Getenv("BRIDGE_CA"))
	pool := x509.NewCertPool()
	if err != nil || !pool.AppendCertsFromPEM(ca) {
		return errors.New("invalid bridge CA")
	}
	cert, err := base64.StdEncoding.DecodeString(os.Getenv("BRIDGE_CERT"))
	if err != nil {
		return err
	}
	key, err := base64.StdEncoding.DecodeString(os.Getenv("BRIDGE_KEY"))
	if err != nil {
		return err
	}
	pair, err := tls.X509KeyPair(cert, key)
	if err != nil {
		return fmt.Errorf("invalid server certificate: %w", err)
	}
	s.TLSConfig = &tls.Config{MinVersion: tls.VersionTLS12, Certificates: []tls.Certificate{pair}}
	f.http.Transport = &http.Transport{TLSClientConfig: &tls.Config{MinVersion: tls.VersionTLS12, RootCAs: pool}}
	return nil
}
