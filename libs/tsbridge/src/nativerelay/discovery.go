package nativerelay

import (
	"net/netip"
	"sort"
)

// Candidates are addresses, never trust roots. The caller must complete pinned
// mutual TLS before adopting a candidate as this PC's media route.
func (m *Manager) OnlinePeers() []string {
	m.mu.Lock()
	defer m.mu.Unlock()
	peers := make([]string, 0, len(m.peers))
	for ip, online := range m.peers {
		a, err := netip.ParseAddr(ip)
		if online && err == nil && netip.MustParsePrefix("100.64.0.0/10").Contains(a) {
			peers = append(peers, ip)
		}
	}
	sort.Strings(peers)
	return peers
}

func probeKey(key string) string { return "\x00probe:" + key }

// The temporary route cannot replace a live route or be used for session media.
func (m *Manager) ProbeRoute(key, ip string, base int) (int, error) {
	return m.ensure(probeKey(key), key, ip, base)
}

func (m *Manager) FinishProbe(key string, localBase int, authenticated bool) bool {
	m.mu.Lock()
	defer m.mu.Unlock()
	trialKey := probeKey(key)
	r := m.routes[trialKey]
	if r == nil || r.localBase != localBase {
		return false
	}
	delete(m.routes, trialKey)
	if !authenticated || r.closed || !m.peers[r.ip] {
		r.closeLocked()
		return false
	}
	if previous := m.routes[key]; previous != nil {
		previous.closeLocked()
	}
	m.routes[key] = r
	return true
}
