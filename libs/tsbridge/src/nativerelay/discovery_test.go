package nativerelay

import (
	"context"
	"io"
	"net"
	"reflect"
	"testing"
	"time"
)

func probeManager(t *testing.T) *Manager {
	t.Helper()
	m := New(func(_ context.Context, _, _ string) (net.Conn, error) {
		a, b := net.Pipe()
		go func() { defer b.Close(); io.Copy(b, b) }()
		return a, nil
	})
	t.Cleanup(func() { m.Retain(nil) })
	m.SetPeers(map[string]bool{"100.64.0.10": true, "100.64.0.11": true})
	return m
}

func TestCandidatesAreOnlineTailnetIPv4Only(t *testing.T) {
	m := probeManager(t)
	m.SetPeers(map[string]bool{
		"100.64.0.11": true, "100.64.0.10": true, "100.64.0.12": false,
		"192.0.2.1": true, "100.128.0.1": true, "invalid": true, "fd7a:115c:a1e0::1": true,
	})
	if got := m.OnlinePeers(); !reflect.DeepEqual(got, []string{"100.64.0.10", "100.64.0.11"}) {
		t.Fatalf("candidats incorrects : %v", got)
	}
	m.SetPeers(nil)
	if got := m.OnlinePeers(); len(got) != 0 {
		t.Fatalf("candidats après pause : %v", got)
	}
}

func TestProbeDoesNotReplaceTrustedRouteBeforeAuthentication(t *testing.T) {
	m := probeManager(t)
	original, err := m.Ensure("pc", "100.64.0.10", 52989)
	if err != nil {
		t.Fatal(err)
	}
	trial, err := m.ProbeRoute("pc", "100.64.0.11", 52989)
	if err != nil {
		t.Fatal(err)
	}
	if m.MediaPort("pc", original, 52998) != original+9 || m.MediaPort("pc", trial, 52998) != 0 {
		t.Fatal("la sonde a remplacé le média avant authentification")
	}
	if m.FinishProbe("pc", trial, false) || !m.Ready("pc") {
		t.Fatal("une identité refusée a changé la route appairée")
	}
}

func TestAuthenticatedProbeAdoptsExistingTCPUDPListeners(t *testing.T) {
	m := probeManager(t)
	trial, err := m.ProbeRoute("pc", "100.64.0.11", 52989)
	if err != nil {
		t.Fatal(err)
	}
	// An address refresh without a saved route must not close its pending probe.
	m.Forget("pc")
	m.Retain(map[string]bool{"pc": true})
	if m.Ready("pc") || m.MediaPort("pc", trial, 52998) != 0 {
		t.Fatal("sonde déjà adoptée")
	}
	if !m.FinishProbe("pc", trial, true) || !m.Ready("pc") {
		t.Fatal("route authentifiée non adoptée")
	}
	if m.MediaPort("pc", trial, 52998) != trial+9 {
		t.Fatal("ports modifiés pendant adoption")
	}
	for _, network := range []string{"tcp", "udp"} {
		offset := -3
		if network == "udp" {
			offset = 9
		}
		c, err := net.DialTimeout(network, endpoint(trial, offset), time.Second)
		if err != nil {
			t.Fatal(err)
		}
		defer c.Close()
		c.SetDeadline(time.Now().Add(2 * time.Second))
		if _, err := io.WriteString(c, "paired"); err != nil {
			t.Fatal(err)
		}
		got := make([]byte, 6)
		if _, err := io.ReadFull(c, got); err != nil || string(got) != "paired" {
			t.Fatalf("écho après adoption : %q, %v", got, err)
		}
	}
	if m.FinishProbe("pc", trial, true) {
		t.Fatal("adoption répétée")
	}
}

func TestProbeCannotOutlivePauseRemovalOrAnotherCandidate(t *testing.T) {
	for _, action := range []string{"pause", "removal", "replacement"} {
		t.Run(action, func(t *testing.T) {
			m := probeManager(t)
			trial, err := m.ProbeRoute("pc", "100.64.0.10", 52989)
			if err != nil {
				t.Fatal(err)
			}
			switch action {
			case "pause":
				m.SetPeers(nil)
			case "removal":
				m.Retain(nil)
			case "replacement":
				// Simulate a stale completion without depending on port reuse.
				if m.FinishProbe("pc", trial+1, true) {
					t.Fatal("autre sonde adoptée")
				}
				if !m.FinishProbe("pc", trial, true) {
					t.Fatal("sonde actuelle perdue")
				}
				return
			}
			if m.FinishProbe("pc", trial, true) || m.Ready("pc") {
				t.Fatal("sonde révoquée adoptée")
			}
		})
	}
}
