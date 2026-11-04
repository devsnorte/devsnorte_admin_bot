package main

import (
	"context"
	"log"
	"sync"
	"time"

	"go.mau.fi/whatsmeow/types"
)

const adminTTL = 10 * time.Minute

type adminEntry struct {
	ids     map[string]bool
	fetched time.Time
}

// adminCache caches the admin identity strings (JID, LID, phone) per group.
type adminCache struct {
	mu    sync.Mutex
	m     map[types.JID]adminEntry
	fetch func(ctx context.Context, group types.JID) (*types.GroupInfo, error)
	now   func() time.Time
}

func newAdminCache(fetch func(context.Context, types.JID) (*types.GroupInfo, error)) *adminCache {
	return &adminCache{m: map[types.JID]adminEntry{}, fetch: fetch, now: time.Now}
}

func (c *adminCache) invalidate(group types.JID) {
	c.mu.Lock()
	delete(c.m, group)
	c.mu.Unlock()
}

// isAdmin reports whether any of the given identities is an admin of group.
// ponytail: mutex held across the network fetch; fine for a few watched groups.
func (c *adminCache) isAdmin(ctx context.Context, group types.JID, ids ...types.JID) bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	e, ok := c.m[group]
	if !ok || c.now().Sub(e.fetched) > adminTTL {
		info, err := c.fetch(ctx, group)
		if err != nil {
			log.Printf("admin cache: refresh %s failed: %v", group, err)
		} else {
			e = adminEntry{ids: adminSet(info), fetched: c.now()}
			c.m[group] = e
		}
	}
	for _, id := range ids {
		if id.IsEmpty() {
			continue
		}
		if e.ids[id.ToNonAD().String()] {
			return true
		}
	}
	return false
}

func adminSet(info *types.GroupInfo) map[string]bool {
	set := map[string]bool{}
	for _, p := range info.Participants {
		if !p.IsAdmin && !p.IsSuperAdmin {
			continue
		}
		for _, j := range []types.JID{p.JID, p.LID, p.PhoneNumber} {
			if !j.IsEmpty() {
				set[j.ToNonAD().String()] = true
			}
		}
	}
	return set
}
