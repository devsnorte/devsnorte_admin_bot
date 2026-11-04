package main

import (
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"strconv"
	"time"
)

const (
	headerTimestamp = "x-bridge-timestamp"
	headerSignature = "x-bridge-signature"
	maxClockSkew    = 300 * time.Second
)

// sign returns hex(HMAC-SHA256(secret, "<ts>.<body>")), lowercase.
func sign(secret string, ts int64, body []byte) string {
	mac := hmac.New(sha256.New, []byte(secret))
	mac.Write([]byte(strconv.FormatInt(ts, 10)))
	mac.Write([]byte("."))
	mac.Write(body)
	return hex.EncodeToString(mac.Sum(nil))
}

// verify checks the timestamp window and the signature in constant time.
func verify(secret, tsHeader, sigHeader string, body []byte, now time.Time) error {
	if secret == "" {
		return errors.New("empty secret")
	}
	ts, err := strconv.ParseInt(tsHeader, 10, 64)
	if err != nil {
		return errors.New("bad timestamp")
	}
	if d := now.Sub(time.Unix(ts, 0)); d > maxClockSkew || d < -maxClockSkew {
		return errors.New("timestamp outside allowed window")
	}
	got, err := hex.DecodeString(sigHeader)
	if err != nil {
		return errors.New("bad signature encoding")
	}
	want, _ := hex.DecodeString(sign(secret, ts, body))
	if !hmac.Equal(got, want) {
		return errors.New("signature mismatch")
	}
	return nil
}
