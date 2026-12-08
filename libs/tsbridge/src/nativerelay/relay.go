// Package nativerelay routes each paired native PC through its own loopback ports.
// It carries encrypted bytes only; the Accio TLS and QUIC pins still authenticate the PC.
package nativerelay

import (
	"context"
	"errors"
	"io"
	"net"
	"net/netip"
	"sort"
	"strconv"
	"sync"
	"time"
)

type DialFunc func(context.Context, string, string) (net.Conn, error)

type Manager struct {
	mu     sync.Mutex
	routes map[string]*route
	peers  map[string]bool
	dial   DialFunc
}

type route struct {
	manager               *Manager
	owner                 string
	ip                    string
	remoteBase, localBase int
	tcp                   net.Listener
	udp                   net.PacketConn
	ctx                   context.Context
	cancel                context.CancelFunc
	// Guarded by manager.mu, including connections still being established.
	closed      bool
	generation  uint64
	connections map[net.Conn]bool
}

func New(dial DialFunc) *Manager {
	return &Manager{routes: make(map[string]*route), dial: dial}
}

// Ensure is idempotent and does no network discovery. The caller supplies only
// metadata received from an authenticated companion and bound to its saved pin.
func (m *Manager) Ensure(key, ip string, base int) (int, error) {
	return m.ensure(key, key, ip, base)
}

func (m *Manager) ensure(key, owner, ip string, base int) (int, error) {
	a, err := netip.ParseAddr(ip)
	if key == "" || owner == "" || len(key) > 256 || err != nil || !netip.MustParsePrefix("100.64.0.0/10").Contains(a) || base < 4 || base > 65526 {
		return 0, errors.New("route native invalide")
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if previous := m.routes[key]; previous != nil {
		if previous.ip == ip && previous.remoteBase == base {
			return previous.localBase, nil
		}
		previous.closeLocked()
		delete(m.routes, key)
	}
	if len(m.routes) >= 64 {
		return 0, errors.New("trop de routes natives")
	}
	// Keep the app's base-3 control / base+9 media contract, using private ephemeral
	// ports. Two PCs with identical remote ports therefore never share a listener.
	for attempt := 0; attempt < 32; attempt++ {
		tcp, err := net.Listen("tcp4", "127.0.0.1:0")
		if err != nil {
			return 0, err
		}
		control := tcp.Addr().(*net.TCPAddr).Port
		if control > 65523 {
			tcp.Close()
			continue
		}
		udp, err := net.ListenPacket("udp4", net.JoinHostPort("127.0.0.1", strconv.Itoa(control+12)))
		if err != nil {
			tcp.Close()
			continue
		}
		ctx, cancel := context.WithCancel(context.Background())
		r := &route{manager: m, owner: owner, ip: ip, remoteBase: base, localBase: control + 3,
			tcp: tcp, udp: udp, ctx: ctx, cancel: cancel, connections: make(map[net.Conn]bool)}
		m.routes[key] = r
		go r.serveTCP()
		go r.serveUDP()
		return r.localBase, nil
	}
	return 0, errors.New("ports du relais natif indisponibles")
}

// SetPeers also revokes existing sessions on pause, logout or peer removal.
func (m *Manager) SetPeers(peers map[string]bool) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.peers = make(map[string]bool, len(peers))
	for ip, online := range peers {
		m.peers[ip] = online
	}
	for _, r := range m.routes {
		if !m.peers[r.ip] {
			r.generation++
			for c := range r.connections {
				c.Close()
			}
		}
	}
}

func (m *Manager) Ready(key string) bool {
	m.mu.Lock()
	defer m.mu.Unlock()
	r := m.routes[key]
	return r != nil && !r.closed && m.peers[r.ip]
}

// Retain releases listeners and pending/live connections of removed PCs.
func (m *Manager) Forget(key string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if r := m.routes[key]; r != nil {
		r.closeLocked()
		delete(m.routes, key)
	}
}

func (m *Manager) Retain(keys map[string]bool) {
	m.mu.Lock()
	defer m.mu.Unlock()
	for key, r := range m.routes {
		if !keys[r.owner] {
			r.closeLocked()
			delete(m.routes, key)
		}
	}
}

// MediaPort refuses unrelated loopback listeners and stale remote metadata.
func (m *Manager) MediaPort(key string, localBase, remotePort int) int {
	m.mu.Lock()
	defer m.mu.Unlock()
	r := m.routes[key]
	if r == nil || r.closed || r.localBase != localBase || r.remoteBase+9 != remotePort {
		return 0
	}
	return r.localBase + 9
}

func (r *route) closeLocked() {
	r.closed = true
	r.cancel()
	r.tcp.Close()
	r.udp.Close()
	for c := range r.connections {
		c.Close()
	}
}

func (r *route) connect(network string, port int, local net.Conn) (net.Conn, error) {
	m := r.manager
	m.mu.Lock()
	allowed := !r.closed && m.peers[r.ip] && len(r.connections) < 128
	generation := r.generation
	if allowed && local != nil {
		r.connections[local] = true
	}
	m.mu.Unlock()
	if !allowed {
		return nil, errors.New("relais natif indisponible")
	}
	ctx, cancel := context.WithTimeout(r.ctx, 10*time.Second)
	defer cancel()
	remote, err := m.dial(ctx, network, net.JoinHostPort(r.ip, strconv.Itoa(port)))
	if err != nil {
		return nil, err
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if r.closed || !m.peers[r.ip] || generation != r.generation {
		remote.Close()
		return nil, errors.New("route native interrompue")
	}
	r.connections[remote] = true
	return remote, nil
}

func (r *route) release(c net.Conn) {
	c.Close()
	r.manager.mu.Lock()
	delete(r.connections, c)
	r.manager.mu.Unlock()
}

func (r *route) serveTCP() {
	for {
		local, err := r.tcp.Accept()
		if err != nil {
			return
		}
		go func() {
			defer r.release(local)
			remote, err := r.connect("tcp", r.remoteBase-3, local)
			if err != nil {
				return
			}
			defer r.release(remote)
			done := make(chan struct{})
			go func() { io.Copy(remote, local); closeWrite(remote); close(done) }()
			io.Copy(local, remote)
			closeWrite(local)
			<-done
		}()
	}
}

func closeWrite(c net.Conn) {
	if half, ok := c.(interface{ CloseWrite() error }); ok {
		half.CloseWrite()
	} else {
		c.Close()
	}
}

func (r *route) serveUDP() {
	var mu sync.Mutex
	sessions := make(map[string]net.Conn)
	buf := make([]byte, 65535)
	for {
		n, addr, err := r.udp.ReadFrom(buf)
		if err != nil {
			return
		}
		key := addr.String()
		mu.Lock()
		remote := sessions[key]
		full := len(sessions) >= 32
		mu.Unlock()
		if remote == nil {
			if full {
				continue
			}
			remote, err = r.connect("udp", r.remoteBase+9, nil)
			if err != nil {
				continue
			}
			mu.Lock()
			sessions[key] = remote
			mu.Unlock()
			go func(remote net.Conn, addr net.Addr) {
				defer r.release(remote)
				defer func() { mu.Lock(); delete(sessions, key); mu.Unlock() }()
				b := make([]byte, 65535)
				for {
					remote.SetReadDeadline(time.Now().Add(60 * time.Second))
					n, err := remote.Read(b)
					if err != nil {
						return
					}
					if _, err = r.udp.WriteTo(b[:n], addr); err != nil {
						return
					}
				}
			}(remote, addr)
		}
		if _, err := remote.Write(buf[:n]); err != nil {
			remote.Close()
		}
	}
}

func (m *Manager) ControlPorts(ip string) []int {
	m.mu.Lock()
	defer m.mu.Unlock()
	var ports []int
	for _, r := range m.routes {
		if r.ip == ip {
			ports = append(ports, r.remoteBase-3)
		}
	}
	sort.Ints(ports)
	return ports
}
