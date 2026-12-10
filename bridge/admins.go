package main

import (
	"context"
	"log"
	"sync"
	"time"

	"go.mau.fi/whatsmeow/types"
)

const (
	adminTTL          = 10 * time.Minute
	adminFetchTimeout = 10 * time.Second
)

type adminEntry struct {
	ids     map[string]bool
	fetched time.Time
}

// adminCache caches the admin identity strings (JID, LID, phone) per group.
type adminCache struct {
	mu         sync.Mutex
	m          map[types.JID]adminEntry
	generation map[types.JID]uint64
	fetch      func(ctx context.Context, group types.JID) (*types.GroupInfo, error)
	now        func() time.Time
}

func newAdminCache(fetch func(context.Context, types.JID) (*types.GroupInfo, error)) *adminCache {
	return &adminCache{m: map[types.JID]adminEntry{}, generation: make(map[types.JID]uint64), fetch: fetch, now: time.Now}
}

func (c *adminCache) invalidate(group types.JID) {
	c.mu.Lock()
	delete(c.m, group)
	c.generation[group]++
	c.mu.Unlock()
}

// isAdmin reports whether any of the given identities is an admin of group.
// A failed refresh or a role change during a fetch makes the result unknown.
func (c *adminCache) isAdmin(ctx context.Context, group types.JID, ids ...types.JID) *bool {
	c.mu.Lock()
	e, ok := c.m[group]
	generation := c.generation[group]
	c.mu.Unlock()

	if !ok || c.now().Sub(e.fetched) > adminTTL {
		fctx, cancel := context.WithTimeout(ctx, adminFetchTimeout)
		info, err := c.fetch(fctx, group)
		cancel()
		if err != nil {
			log.Printf("admin cache: refresh %s failed: %v", group, err)
			return nil
		}
		e = adminEntry{ids: adminSet(info), fetched: c.now()}
		c.mu.Lock()
		if generation != c.generation[group] {
			c.mu.Unlock()
			return nil
		}
		c.m[group] = e
		c.mu.Unlock()
	}
	res := false
	for _, id := range ids {
		if !id.IsEmpty() && e.ids[id.ToNonAD().String()] {
			res = true
			break
		}
	}
	return &res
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
