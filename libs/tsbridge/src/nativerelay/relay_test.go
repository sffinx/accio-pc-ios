package nativerelay

import (
	"context"
	"fmt"
	"io"
	"net"
	"strconv"
	"sync"
	"testing"
	"time"
)

func endpoint(base, offset int) string {
	return net.JoinHostPort("127.0.0.1", strconv.Itoa(base+offset))
}

func TestPairedRoutesTCPUDPAndPause(t *testing.T) {
	var mu sync.Mutex
	var calls []string
	m := New(func(_ context.Context, network, address string) (net.Conn, error) {
		mu.Lock()
		calls = append(calls, network+" "+address)
		mu.Unlock()
		a, b := net.Pipe()
		go func() { defer b.Close(); io.Copy(b, b) }()
		return a, nil
	})
	t.Cleanup(func() { m.Retain(nil) })
	one, err := m.Ensure("one", "100.64.0.10", 52989)
	if err != nil {
		t.Fatal(err)
	}
	two, err := m.Ensure("two", "100.64.0.11", 52989)
	if err != nil {
		t.Fatal(err)
	}
	if one == two {
		t.Fatal("les deux PC partagent une route")
	}
	again, err := m.Ensure("one", "100.64.0.10", 52989)
	if err != nil || again != one {
		t.Fatal("route instable")
	}
	if m.Ready("one") {
		t.Fatal("route active avant connexion")
	}
	m.SetPeers(map[string]bool{"100.64.0.10": true, "100.64.0.11": true})
	var live []net.Conn
	for i, base := range []int{one, two} {
		for _, network := range []string{"tcp", "udp"} {
			offset := -3
			if network == "udp" {
				offset = 9
			}
			c, err := net.DialTimeout(network, endpoint(base, offset), time.Second)
			if err != nil {
				t.Fatal(err)
			}
			defer c.Close()
			live = append(live, c)
			c.SetDeadline(time.Now().Add(2 * time.Second))
			payload := fmt.Sprintf("message-%d-%s", i, network)
			if _, err := io.WriteString(c, payload); err != nil {
				t.Fatal(err)
			}
			got := make([]byte, len(payload))
			if _, err := io.ReadFull(c, got); err != nil || string(got) != payload {
				t.Fatalf("écho %s : %q, %v", network, got, err)
			}
		}
	}
	mu.Lock()
	seen := make(map[string]bool)
	for _, call := range calls {
		seen[call] = true
	}
	mu.Unlock()
	for _, ip := range []string{"100.64.0.10", "100.64.0.11"} {
		for _, expected := range []string{"tcp " + ip + ":52986", "udp " + ip + ":52998"} {
			if !seen[expected] {
				t.Errorf("destination incorrecte : %s", expected)
			}
		}
	}
	if m.MediaPort("one", one, 52998) != one+9 || m.MediaPort("two", one, 52998) != 0 ||
		m.MediaPort("one", one, 52999) != 0 {
		t.Fatal("port média non lié au PC")
	}
	// No listener on base+1: the administrative port is never forwarded.
	if c, err := net.DialTimeout("tcp", endpoint(one, 1), 100*time.Millisecond); err == nil {
		c.Close()
		t.Fatal("administration exposée")
	}
	m.SetPeers(nil)
	if m.Ready("one") {
		t.Fatal("route active pendant la pause")
	}
	for _, c := range []net.Conn{live[0], live[2]} {
		c.SetReadDeadline(time.Now().Add(time.Second))
		if _, err := c.Read(make([]byte, 1)); err == nil {
			t.Fatal("TCP maintenu après pause")
		}
	}
	m.SetPeers(map[string]bool{"100.64.0.10": true})
	if !m.Ready("one") || m.Ready("two") {
		t.Fatal("reprise du mauvais PC")
	}
	m.Retain(map[string]bool{"two": true})
	if m.MediaPort("one", one, 52998) != 0 {
		t.Fatal("route supprimée encore utilisable")
	}
	if c, err := net.DialTimeout("tcp", endpoint(one, -3), time.Second); err == nil {
		c.Close()
		t.Fatal("écoute du PC retiré encore ouverte")
	}
}

func TestInvalidRoutes(t *testing.T) {
	m := New(nil)
	for _, ip := range []string{"", "127.0.0.1", "192.168.1.1", "100.63.255.255", "100.128.0.1", "fd00::1", "100.64.0.1:42"} {
		if _, err := m.Ensure("pc", ip, 52989); err == nil {
			t.Errorf("IP acceptée : %s", ip)
		}
	}
	for _, base := range []int{-1, 0, 3, 65527, 99999} {
		if _, err := m.Ensure("pc", "100.64.0.1", base); err == nil {
			t.Errorf("port accepté : %d", base)
		}
	}
}

func TestPauseDuringDialAndReplacement(t *testing.T) {
	entered, complete := make(chan struct{}), make(chan struct{})
	m := New(func(ctx context.Context, _, _ string) (net.Conn, error) {
		close(entered)
		select {
		case <-complete:
		case <-ctx.Done():
			return nil, ctx.Err()
		}
		a, b := net.Pipe()
		go func() { defer b.Close(); io.Copy(b, b) }()
		return a, nil
	})
	t.Cleanup(func() { m.Retain(nil) })
	base, err := m.Ensure("pc", "100.64.0.10", 52989)
	if err != nil {
		t.Fatal(err)
	}
	m.SetPeers(map[string]bool{"100.64.0.10": true})
	c, err := net.DialTimeout("tcp", endpoint(base, -3), time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	select {
	case <-entered:
	case <-time.After(time.Second):
		t.Fatal("connexion absente")
	}
	m.SetPeers(nil)
	m.SetPeers(map[string]bool{"100.64.0.10": true})
	close(complete)
	c.SetReadDeadline(time.Now().Add(time.Second))
	if _, err := c.Read(make([]byte, 1)); err == nil {
		t.Fatal("connexion antérieure à la pause réutilisée")
	}
	if _, err := m.Ensure("pc", "100.64.0.11", 53989); err != nil {
		t.Fatal(err)
	}
	if m.MediaPort("pc", base, 52998) != 0 {
		t.Fatal("ancienne destination conservée")
	}
}
