package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"log"
	"net/http"
	"net/http/httptest"
	"os"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"go.mau.fi/whatsmeow/proto/waCommon"
	"go.mau.fi/whatsmeow/proto/waE2E"
	"go.mau.fi/whatsmeow/types"
	"go.mau.fi/whatsmeow/types/events"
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
		ok   bool
	}{
		{"conversation", &waE2E.Message{Conversation: proto.String("oi")}, "text", str("oi"), true},
		{"extended", &waE2E.Message{ExtendedTextMessage: &waE2E.ExtendedTextMessage{Text: proto.String("link")}}, "text", str("link"), true},
		{"image caption", &waE2E.Message{ImageMessage: &waE2E.ImageMessage{Caption: proto.String("foto")}}, "image", str("foto"), true},
		{"image no caption", &waE2E.Message{ImageMessage: &waE2E.ImageMessage{}}, "image", nil, true},
		{"sticker", &waE2E.Message{StickerMessage: &waE2E.StickerMessage{}}, "sticker", nil, true},
		{"silent animated sticker", animatedSticker("image/webp"), "sticker", nil, true},
		{"empty audio sticker wrapper", &waE2E.Message{AudioStickerMessage: &waE2E.FutureProofMessage{}}, "", nil, false},
		{"video without caption", &waE2E.Message{VideoMessage: &waE2E.VideoMessage{}}, "other", nil, true},
		{"document without caption", &waE2E.Message{DocumentMessage: &waE2E.DocumentMessage{}}, "other", nil, true},
		{"location", &waE2E.Message{LocationMessage: &waE2E.LocationMessage{}}, "other", nil, true},
		{"poll", &waE2E.Message{PollCreationMessageV3: &waE2E.PollCreationMessage{}}, "other", nil, true},
		{"video caption", &waE2E.Message{VideoMessage: &waE2E.VideoMessage{Caption: proto.String("v")}}, "other", str("v"), true},
		{"pdf filename", &waE2E.Message{DocumentMessage: &waE2E.DocumentMessage{FileName: proto.String("Livro.PDF")}}, "pdf", str("Livro.PDF"), true},
		{"pdf mime", &waE2E.Message{DocumentMessage: &waE2E.DocumentMessage{Mimetype: proto.String("application/pdf")}}, "pdf", nil, true},
		{"document caption", &waE2E.Message{DocumentMessage: &waE2E.DocumentMessage{Caption: proto.String("d")}}, "other", str("d"), true},
		{"skdm only", &waE2E.Message{SenderKeyDistributionMessage: &waE2E.SenderKeyDistributionMessage{}}, "", nil, false},
		{"protocol", &waE2E.Message{ProtocolMessage: &waE2E.ProtocolMessage{}}, "", nil, false},
		{"reaction", &waE2E.Message{ReactionMessage: &waE2E.ReactionMessage{}}, "", nil, false},
		{"voice note", &waE2E.Message{AudioMessage: &waE2E.AudioMessage{PTT: proto.Bool(true)}}, "voice_note", nil, true},
		{"audio file", &waE2E.Message{AudioMessage: &waE2E.AudioMessage{}}, "audio", nil, true},
		{"group status", &waE2E.Message{GroupStatusMessage: &waE2E.FutureProofMessage{}}, "group_status", nil, true},
		{"group status v2", &waE2E.Message{GroupStatusMessageV2: &waE2E.FutureProofMessage{}}, "group_status", nil, true},
		{"group status mention", &waE2E.Message{GroupStatusMentionMessage: &waE2E.FutureProofMessage{}}, "group_status", nil, true},
		{"status image", &waE2E.Message{ImageMessage: &waE2E.ImageMessage{ContextInfo: &waE2E.ContextInfo{IsGroupStatus: proto.Bool(true)}}}, "group_status", nil, true},
		{"empty", &waE2E.Message{}, "", nil, false},
		{"nil", nil, "", nil, false},
	}
	for _, c := range cases {
		kind, text, ok := extract(c.msg)
		if ok != c.ok || kind != c.kind {
			t.Errorf("%s: got (%q, ok=%t) want (%q, ok=%t)", c.name, kind, ok, c.kind, c.ok)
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
	pnDevice := types.JID{User: "5591999999999", Server: types.DefaultUserServer, Device: 3}
	if p := senderPhone(lid, pn); p == nil || *p != "5591999999999" {
		t.Errorf("alt phone: %v", p)
	}
	if p := senderPhone(lid, pnDevice); p == nil || *p != "5591999999999" {
		t.Errorf("alt phone with device: %v", p)
	}
	if p := senderPhone(pn, types.EmptyJID); p == nil || *p != "5591999999999" {
		t.Errorf("sender phone: %v", p)
	}
	if p := senderPhone(lid, types.EmptyJID); p != nil {
		t.Errorf("lid only should be nil, got %v", *p)
	}
}

func TestResolvePhoneLIDLookup(t *testing.T) {
	lid := types.JID{User: "111", Server: types.HiddenUserServer, Device: 5}
	pn := types.NewJID("5591", types.DefaultUserServer)
	var asked types.JID
	hit := func(_ context.Context, l types.JID) (types.JID, error) { asked = l; return pn, nil }
	miss := func(context.Context, types.JID) (types.JID, error) { return types.EmptyJID, errors.New("none") }

	if p := resolvePhone(context.Background(), lid, types.EmptyJID, hit); p == nil || *p != "5591" {
		t.Errorf("lookup hit: %v", p)
	}
	if asked.Device != 0 {
		t.Errorf("lookup should use non-AD LID, got %v", asked)
	}
	if p := resolvePhone(context.Background(), lid, types.EmptyJID, miss); p != nil {
		t.Errorf("lookup miss should be nil, got %v", *p)
	}
	if p := resolvePhone(context.Background(), lid, types.EmptyJID, nil); p != nil {
		t.Errorf("no lookup should be nil, got %v", *p)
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
	is := func(want bool, ids ...types.JID) {
		t.Helper()
		got := c.isAdmin(ctx, group, ids...)
		if got == nil || *got != want {
			t.Errorf("isAdmin(%v) = %v, want %t", ids, got, want)
		}
	}

	is(true, admin)
	is(true, member, adminPN)
	is(true, types.JID{User: "111", Server: types.HiddenUserServer, Device: 7})
	is(false, member)
	if calls != 1 {
		t.Errorf("expected cached, calls=%d", calls)
	}
	c.invalidate(group)
	is(true, admin)
	if calls != 2 {
		t.Errorf("invalidate did not refetch, calls=%d", calls)
	}
	failing = true
	clock = clock.Add(adminTTL + time.Second)
	for _, id := range []types.JID{admin, member} {
		if got := c.isAdmin(ctx, group, id); got != nil {
			t.Fatalf("expired role returned after refresh failure for %s", id)
		}
	}

	// No entry at all and fetch failing: unknown, not "not admin".
	c.invalidate(group)
	if got := c.isAdmin(ctx, group, admin); got != nil {
		t.Errorf("unknown expected nil, got %t", *got)
	}
}

func TestGroupChangeDuringRoleRefreshReturnsUnknown(t *testing.T) {
	group := types.NewJID("1", types.GroupServer)
	var c *adminCache
	c = newAdminCache(func(context.Context, types.JID) (*types.GroupInfo, error) {
		c.invalidate(group)
		return &types.GroupInfo{}, nil
	})
	if role := c.isAdmin(context.Background(), group, types.NewJID("2", types.HiddenUserServer)); role != nil {
		t.Fatal("used a role list invalidated while fetching")
	}
}

func TestMediaAndVoiceNotesUseSeparateBoundedQueues(t *testing.T) {
	b := testBridge(false, nil)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	b.ctx = ctx
	b.messages = make(chan *events.Message, 1)
	b.mediaMessages = make(chan *events.Message, 1)

	picture := msgEvent(imageMsg("image/jpeg", 4))
	voice := msgEvent(&waE2E.Message{AudioMessage: &waE2E.AudioMessage{PTT: proto.Bool(true)}})
	b.handleMessage(picture)
	b.handleMessage(voice)
	cancel()
	b.handleMessage(voice) // a full queue unblocks on shutdown
	if <-b.mediaMessages != picture || <-b.messages != voice {
		t.Fatal("voice note was queued behind media decoding")
	}
}

func TestReplayCache(t *testing.T) {
	c := newReplayCache()
	if c.seen("a", now) {
		t.Error("first sighting reported as replay")
	}
	if !c.seen("a", now.Add(time.Second)) {
		t.Error("replay not detected")
	}
	if c.seen("a", now.Add(2*maxClockSkew+time.Second)) {
		t.Error("expired entry should have been pruned")
	}
}

type fakeActs struct {
	deletes, removes, warnings int
	rankings                   int
	rankingGroup               types.JID
	rankingDay, rankingText    string
	warned                     types.JID
	warningErr                 error
	removed, sender            types.JID
}

func (f *fakeActs) Delete(_ context.Context, _, sender types.JID, _ string) error {
	f.deletes++
	f.sender = sender
	return nil
}
func (f *fakeActs) Remove(_ context.Context, _, jid types.JID) error {
	f.removes++
	f.removed = jid
	return errors.New("wa failed")
}

func (f *fakeActs) Warn(_ context.Context, _, jid types.JID, _, _ string) error {
	f.warnings++
	f.warned = jid
	return f.warningErr
}

func newAPI(f *fakeActs) *apiServer {
	return &apiServer{
		secret:  "s3cret",
		watch:   map[types.JID]bool{types.NewJID("120363", types.GroupServer): true},
		acts:    f,
		health:  func() (bool, bool) { return true, false },
		now:     func() time.Time { return now },
		replays: newReplayCache(),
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
	del := `{"group_jid":"120363@g.us","sender_jid":"111:5@lid","message_id":"ABC"}`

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
	if f.sender.Device != 0 || f.sender.User != "111" {
		t.Errorf("delete sender not normalised: %v", f.sender)
	}
	if r := do(h, "POST", "/actions/remove", `{"group_jid":"120363@g.us","jid":"111:5@lid"}`, true); r.Code != 502 {
		t.Errorf("remove failure should be 502, got %d", r.Code)
	}
	if f.removed.Device != 0 || f.removed.User != "111" {
		t.Errorf("remove jid not normalised: %v", f.removed)
	}
	if r := do(h, "GET", "/health", "", false); r.Code != 200 || !strings.Contains(r.Body.String(), `"logged_in":false`) {
		t.Errorf("health: %d %s", r.Code, r.Body)
	}
}

func TestAPIReplayRejected(t *testing.T) {
	f := &fakeActs{}
	h := newAPI(f).routes()
	del := `{"group_jid":"120363@g.us","sender_jid":"111@lid","message_id":"ABC"}`
	if r := do(h, "POST", "/actions/delete", del, true); r.Code != 200 {
		t.Fatalf("first: %d", r.Code)
	}
	if r := do(h, "POST", "/actions/delete", del, true); r.Code != 401 {
		t.Errorf("replay should be 401, got %d", r.Code)
	}
	if f.deletes != 1 {
		t.Errorf("replay executed the action, deletes=%d", f.deletes)
	}
}

func testBridge(admin bool, fetchErr error) *bridge {
	group := types.NewJID("120363", types.GroupServer)
	return &bridge{
		watch: map[types.JID]bool{group: true},
		admins: newAdminCache(func(context.Context, types.JID) (*types.GroupInfo, error) {
			if fetchErr != nil {
				return nil, fetchErr
			}
			return &types.GroupInfo{Participants: []types.GroupParticipant{
				{JID: types.NewJID("111", types.HiddenUserServer), IsAdmin: admin},
			}}, nil
		}),
	}
}

func msgEvent(m *waE2E.Message) *events.Message {
	return &events.Message{
		Info: types.MessageInfo{
			MessageSource: types.MessageSource{
				Chat:    types.NewJID("120363", types.GroupServer),
				Sender:  types.JID{User: "111", Server: types.HiddenUserServer, Device: 5},
				IsGroup: true,
			},
			ID:        "MSG1",
			PushName:  "Fulano",
			Timestamp: now,
		},
		Message: m,
	}
}

func TestBuildContentAndSender(t *testing.T) {
	b := testBridge(true, nil)
	msg, ok := b.build(context.Background(), msgEvent(&waE2E.Message{Conversation: proto.String("bom dia")}))
	if !ok {
		t.Fatal("not forwarded")
	}
	if msg.SenderJID != "111@lid" {
		t.Errorf("sender_jid not normalised: %s", msg.SenderJID)
	}
	if msg.SenderIsAdmin == nil || !*msg.SenderIsAdmin || msg.Edited || msg.ID != "MSG1" {
		t.Errorf("unexpected: %+v", msg)
	}
	raw, _ := json.Marshal(msg)
	if !strings.Contains(string(raw), `"edited":false`) || !strings.Contains(string(raw), `"sender_phone":null`) {
		t.Errorf("json: %s", raw)
	}
}

func TestBuildDropsSKDMOnly(t *testing.T) {
	b := testBridge(true, nil)
	m := &waE2E.Message{SenderKeyDistributionMessage: &waE2E.SenderKeyDistributionMessage{}}
	if _, ok := b.build(context.Background(), msgEvent(m)); ok {
		t.Error("SKDM-only message was forwarded")
	}
}

func TestBuildEdit(t *testing.T) {
	b := testBridge(false, nil)
	edit := &waE2E.Message{ProtocolMessage: &waE2E.ProtocolMessage{
		TimestampMS:   proto.Int64(now.UnixMilli() + 123),
		Key:           &waCommon.MessageKey{ID: proto.String("ORIG")},
		EditedMessage: &waE2E.Message{Conversation: proto.String("aposta aqui")},
	}}
	e := msgEvent(edit)
	e.Info.ID = "EDITID"
	e.IsEdit = true
	msg, ok := b.build(context.Background(), e)
	if msg.EditedAt != time.UnixMilli(now.UnixMilli()+123).UTC().Format(time.RFC3339Nano) {
		t.Fatalf("protocol edit timestamp lost: %s", msg.EditedAt)
	}
	if !ok || msg.ID != "ORIG" || !msg.Edited || msg.Text == nil || *msg.Text != "aposta aqui" {
		t.Errorf("edit: ok=%t %+v", ok, msg)
	}

	noKey := msgEvent(&waE2E.Message{ProtocolMessage: &waE2E.ProtocolMessage{
		EditedMessage: &waE2E.Message{Conversation: proto.String("x")},
	}})
	noKey.IsEdit = true
	if _, ok := b.build(context.Background(), noKey); ok {
		t.Error("edit without original id must not be forwarded")
	}
}

func TestBuildAdminUnknown(t *testing.T) {
	b := testBridge(true, errors.New("down"))
	msg, ok := b.build(context.Background(), msgEvent(&waE2E.Message{Conversation: proto.String("oi")}))
	if !ok || msg.SenderIsAdmin != nil {
		t.Fatalf("expected unknown admin, got %+v", msg.SenderIsAdmin)
	}
	raw, _ := json.Marshal(msg)
	if !strings.Contains(string(raw), `"sender_is_admin":null`) {
		t.Errorf("json: %s", raw)
	}
}

func TestForwarderRetryClassification(t *testing.T) {
	for status, wantCalls := range map[int]int32{200: 1, 401: 1, 404: 1, 422: 1, 408: 3, 429: 3, 500: 3} {
		var calls atomic.Int32
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if calls.Add(1) >= 3 {
				w.WriteHeader(200)
				return
			}
			w.WriteHeader(status)
		}))
		f := newForwarder(srv.URL, "s")
		f.sleep = func(context.Context, time.Duration) {}
		f.send(context.Background(), "id", []byte(`{}`))
		srv.Close()
		if calls.Load() != wantCalls {
			t.Errorf("status %d: %d calls, want %d", status, calls.Load(), wantCalls)
		}
	}
}

func TestForwarderDoesNotFollowRedirects(t *testing.T) {
	var targetCalls, srcCalls atomic.Int32
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		targetCalls.Add(1)
		w.WriteHeader(200) // like a login page: looks like success
	}))
	defer target.Close()
	src := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		srcCalls.Add(1)
		http.Redirect(w, r, target.URL, http.StatusTemporaryRedirect)
	}))
	defer src.Close()

	f := newForwarder(src.URL, "s")
	f.sleep = func(context.Context, time.Duration) {}
	var logs bytes.Buffer
	log.SetOutput(&logs)
	defer log.SetOutput(os.Stderr)
	f.send(context.Background(), "id", []byte(`{}`))

	if targetCalls.Load() != 0 {
		t.Error("redirect was followed")
	}
	if srcCalls.Load() != 1 {
		t.Errorf("%d calls, want 1 (3xx is permanent, no retry)", srcCalls.Load())
	}
	if !strings.Contains(logs.String(), "LOST") {
		t.Errorf("redirect not logged loudly: %q", logs.String())
	}
}
