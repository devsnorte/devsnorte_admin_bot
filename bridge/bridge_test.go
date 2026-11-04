package main

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
	"time"

	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/types"
	"google.golang.org/protobuf/proto"
)

var now = time.Unix(1_800_000_000, 0)

func TestSignVerify(t *testing.T) {
	body := []byte(`{"a":1}`)
	ts := now.Unix()
	sig := sign("s3cret", ts, body)
	tsS := strconv.FormatInt(ts, 10)

	if err := verify("s3cret", tsS, sig, body, now); err != nil {
		t.Fatalf("round trip: %v", err)
	}
	if verify("s3cret", tsS, sig, []byte(`{"a":2}`), now) == nil {
		t.Error("tampered body accepted")
	}
	if verify("other", tsS, sig, body, now) == nil {
		t.Error("wrong secret accepted")
	}
	if verify("s3cret", tsS, sig, body, now.Add(301*time.Second)) == nil {
		t.Error("stale timestamp accepted")
	}
	if verify("s3cret", tsS, sig, body, now.Add(-301*time.Second)) == nil {
		t.Error("future timestamp accepted")
	}
	if verify("s3cret", "garbage", sig, body, now) == nil {
		t.Error("garbage timestamp accepted")
	}
	if verify("s3cret", tsS, "zz", body, now) == nil {
		t.Error("garbage signature accepted")
	}
	if verify("", tsS, sign("", ts, body), body, now) == nil {
		t.Error("empty secret accepted")
	}
}

func TestExtract(t *testing.T) {
	str := func(s string) *string { return &s }
	cases := []struct {
		name string
		msg  *waE2E.Message
		kind string
		text *string
	}{
		{"conversation", &waE2E.Message{Conversation: proto.String("oi")}, "text", str("oi")},
		{"extended", &waE2E.Message{ExtendedTextMessage: &waE2E.ExtendedTextMessage{Text: proto.String("link")}}, "text", str("link")},
		{"image caption", &waE2E.Message{ImageMessage: &waE2E.ImageMessage{Caption: proto.String("foto")}}, "image", str("foto")},
		{"image no caption", &waE2E.Message{ImageMessage: &waE2E.ImageMessage{}}, "image", nil},
		{"sticker", &waE2E.Message{StickerMessage: &waE2E.StickerMessage{}}, "sticker", nil},
		{"unknown", &waE2E.Message{AudioMessage: &waE2E.AudioMessage{}}, "other", nil},
		{"empty", &waE2E.Message{}, "other", nil},
	}
	for _, c := range cases {
		kind, text := extract(c.msg)
		if kind != c.kind {
			t.Errorf("%s: kind %q want %q", c.name, kind, c.kind)
		}
		if (text == nil) != (c.text == nil) || (text != nil && *text != *c.text) {
			t.Errorf("%s: text %v want %v", c.name, text, c.text)
		}
	}
}

func TestParseWatchGroups(t *testing.T) {
	got, err := parseWatchGroups(" 120363@g.us , ,456@g.us,")
	if err != nil || len(got) != 2 {
		t.Fatalf("got %v, %v", got, err)
	}
	for _, bad := range []string{"", " , ", "123@s.whatsapp.net", "a@b@c", "nonsense"} {
		if _, err := parseWatchGroups(bad); err == nil {
			t.Errorf("%q accepted", bad)
		}
	}
}

func TestSenderPhone(t *testing.T) {
	lid := types.NewJID("111", types.HiddenUserServer)
	pn := types.NewJID("5591999999999", types.DefaultUserServer)
	if p := senderPhone(lid, pn); p == nil || *p != "5591999999999" {
		t.Errorf("alt phone: %v", p)
	}
	if p := senderPhone(pn, types.EmptyJID); p == nil || *p != "5591999999999" {
		t.Errorf("sender phone: %v", p)
	}
	if p := senderPhone(lid, types.EmptyJID); p != nil {
		t.Errorf("lid only should be nil, got %v", *p)
	}
}

func TestAdminCache(t *testing.T) {
	group := types.NewJID("1", types.GroupServer)
	admin := types.NewJID("111", types.HiddenUserServer)
	adminPN := types.NewJID("5591", types.DefaultUserServer)
	member := types.NewJID("222", types.HiddenUserServer)
	calls := 0
	failing := false
	c := newAdminCache(func(context.Context, types.JID) (*types.GroupInfo, error) {
		calls++
		if failing {
			return nil, errors.New("boom")
		}
		return &types.GroupInfo{Participants: []types.GroupParticipant{
			{JID: admin, PhoneNumber: adminPN, IsAdmin: true},
			{JID: member},
		}}, nil
	})
	clock := now
	c.now = func() time.Time { return clock }
	ctx := context.Background()

	if !c.isAdmin(ctx, group, admin) || !c.isAdmin(ctx, group, member, adminPN) {
		t.Error("admin not recognised via JID or phone")
	}
	if c.isAdmin(ctx, group, member) {
		t.Error("member treated as admin")
	}
	if calls != 1 {
		t.Errorf("expected cached, calls=%d", calls)
	}
	c.invalidate(group)
	c.isAdmin(ctx, group, admin)
	if calls != 2 {
		t.Errorf("invalidate did not refetch, calls=%d", calls)
	}
	failing = true
	clock = clock.Add(adminTTL + time.Second)
	if !c.isAdmin(ctx, group, admin) {
		t.Error("stale entry not used on refresh failure")
	}
}

type fakeActs struct{ deletes, removes int }

func (f *fakeActs) Delete(context.Context, types.JID, types.JID, string) error {
	f.deletes++
	return nil
}
func (f *fakeActs) Remove(context.Context, types.JID, types.JID) error {
	f.removes++
	return errors.New("wa failed")
}

func newAPI(f *fakeActs) *apiServer {
	return &apiServer{
		secret: "s3cret",
		watch:  map[types.JID]bool{types.NewJID("120363", types.GroupServer): true},
		acts:   f,
		health: func() (bool, bool) { return true, false },
		now:    func() time.Time { return now },
	}
}

func do(h http.Handler, method, path, body string, signed bool) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, path, strings.NewReader(body))
	if signed {
		ts := now.Unix()
		req.Header.Set(headerTimestamp, strconv.FormatInt(ts, 10))
		req.Header.Set(headerSignature, sign("s3cret", ts, []byte(body)))
	}
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	return rec
}

func TestAPI(t *testing.T) {
	f := &fakeActs{}
	h := newAPI(f).routes()
	del := `{"group_jid":"120363@g.us","sender_jid":"111@lid","message_id":"ABC"}`

	if r := do(h, "GET", "/actions/delete", "", false); r.Code != 405 {
		t.Errorf("method: %d", r.Code)
	}
	if r := do(h, "POST", "/actions/delete", del, false); r.Code != 401 {
		t.Errorf("unsigned: %d", r.Code)
	}
	if r := do(h, "POST", "/actions/delete", `{"group_jid":"999@g.us","sender_jid":"111@lid","message_id":"A"}`, true); r.Code != 400 {
		t.Errorf("unwatched group: %d", r.Code)
	}
	if r := do(h, "POST", "/actions/delete", `{"group_jid":"120363@g.us","sender_jid":"","message_id":"A"}`, true); r.Code != 400 {
		t.Errorf("bad sender: %d", r.Code)
	}
	if f.deletes != 0 {
		t.Fatal("action ran on a rejected request")
	}
	if r := do(h, "POST", "/actions/delete", del, true); r.Code != 200 || f.deletes != 1 {
		t.Errorf("delete: %d %s", r.Code, r.Body)
	}
	if r := do(h, "POST", "/actions/remove", `{"group_jid":"120363@g.us","jid":"111@lid"}`, true); r.Code != 502 {
		t.Errorf("remove failure should be 502, got %d", r.Code)
	}
	if r := do(h, "GET", "/health", "", false); r.Code != 200 || !strings.Contains(r.Body.String(), `"logged_in":false`) {
		t.Errorf("health: %d %s", r.Code, r.Body)
	}
}
