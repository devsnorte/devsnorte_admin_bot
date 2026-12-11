package main

import (
	"context"
	"encoding/json"
	"testing"

	"go.mau.fi/whatsmeow/types"
)

func (f *fakeActs) PostRanking(_ context.Context, group types.JID, day, text string) error {
	f.rankings++
	f.rankingGroup, f.rankingDay, f.rankingText = group, day, text
	return nil
}

func TestDailyRanking(t *testing.T) {
	f := &fakeActs{}
	h := newAPI(f).routes()
	for _, tc := range []struct {
		group, day, text string
		signed           bool
		want             int
	}{
		{"120363@g.us", "2026-12-11", "resumo", false, 401},
		{"other@g.us", "2026-12-11", "resumo", true, 400},
		{"120363@g.us", "2026-02-30", "resumo", true, 400},
		{"120363@g.us", "2026-12-11", "  ", true, 400},
		{"120363@g.us", "2026-12-11", "resumo", true, 200},
	} {
		body, err := json.Marshal(map[string]string{"group_jid": tc.group, "date": tc.day, "text": tc.text})
		if err != nil {
			t.Fatal(err)
		}
		if code := do(h, "POST", "/actions/ranking", string(body), tc.signed).Code; code != tc.want {
			t.Errorf("got %d, want %d", code, tc.want)
		}
	}
	group := types.NewJID("120363", types.GroupServer)
	if f.rankings != 1 || f.rankingGroup != group || f.rankingDay != "2026-12-11" || f.rankingText != "resumo" {
		t.Fatal("wrong group post")
	}
	id := rankingID(group, f.rankingDay)
	if id != rankingID(group, f.rankingDay) || id == rankingID(group, "2026-12-12") || id == rankingID(types.NewJID("111", types.GroupServer), f.rankingDay) {
		t.Fatal("wrong daily identity")
	}
}
