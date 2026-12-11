package main

import (
	"fmt"
	"testing"

	"go.mau.fi/whatsmeow/types"
)

func TestPrivateWarning(t *testing.T) {
	f := &fakeActs{}
	h := newAPI(f).routes()
	body := func(group, jid string) string {
		return fmt.Sprintf(`{"group_jid":%q,"jid":%q,"message_id":"M1","text":"aviso"}`, group, jid)
	}
	for _, tc := range []struct {
		group, jid string
		signed     bool
		want       int
	}{
		{"120363@g.us", "111:4@lid", false, 401},
		{"999@g.us", "111@lid", true, 400},
		{"120363@g.us", "120363@g.us", true, 400},
		{"120363@g.us", "status@broadcast", true, 400},
		{"120363@g.us", "111:4@lid", true, 200},
	} {
		if got := do(h, "POST", "/actions/warn", body(tc.group, tc.jid), tc.signed).Code; got != tc.want {
			t.Errorf("warning request: got %d, want %d", got, tc.want)
		}
	}
	if f.warnings != 1 || f.warned != types.NewJID("111", types.HiddenUserServer) {
		t.Fatalf("unexpected warnings: %+v", f)
	}
	f.warningErr = errWarningRecipient
	if got := do(h, "POST", "/actions/warn", body("120363@g.us", "222@lid"), true).Code; got != 409 {
		t.Fatalf("ineligible member: %d", got)
	}
}

func TestWarningMembershipAndMessageIdentity(t *testing.T) {
	lid := types.NewJID("111", types.HiddenUserServer)
	phone := types.NewJID("5591", types.DefaultUserServer)
	group := types.NewJID("120363", types.GroupServer)
	info := &types.GroupInfo{Participants: []types.GroupParticipant{{JID: lid, PhoneNumber: phone}}}
	if !warningRecipient(info, lid) || !warningRecipient(info, phone) || warningRecipient(info, types.NewJID("222", types.HiddenUserServer)) {
		t.Fatal("warning membership mismatch")
	}
	info.Participants[0].IsSuperAdmin = true
	if warningRecipient(info, phone) {
		t.Fatal("admin must be skipped")
	}
	id := warningID(group, lid, "M1")
	if id != warningID(group, lid, "M1") || id == warningID(group, lid, "M2") || id == warningID(group, phone, "M1") {
		t.Fatal("warning retry identifier mismatch")
	}
}
