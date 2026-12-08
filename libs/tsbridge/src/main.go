// Moonlight Bureau: Tailscale inside the app, without the Tailscale app and without an iOS VPN.
//
// tsnet runs a Tailscale node in the app process (userspace WireGuard and network stack). The
// bridge listens on 127.0.0.1 for the Sunshine ports (default base 47989 and the 48989 base of a
// second instance), TCP and UDP, and relays everything to the PC over the tailnet. Moonlight
// then connects to 127.0.0.1. The PC is found by itself: the online computer of the account
// that answers on the Accio channel or a historical discovery port (a preferred name, if
// given, is tried first). A reachable port is only a candidate, never proof of its identity.
//
// Built as a C archive for iOS (go build -tags ts_omit_logtail -buildmode=c-archive), called from
// Objective-C. The tag keeps tsnet from uploading its logs to Tailscale (sans_envoi_journaux.go).
package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"tailscale.com/ipn"
	"tailscale.com/ipn/ipnstate"
	"tailscale.com/tsnet"
)

var (
	mu         sync.Mutex
	started    bool
	server     *tsnet.Server
	state      = "Démarrage"
	authURL    string
	selfIP     string
	targetIP   string
	targetName string
	preferred  string
	// Name of this device in Tailscale, given again at each login (a sign-out clears it)
	hostName   string
	account    string
	forwarding bool
	loggedOut  bool
	// "Accès partout" suspended on this iPhone: Tailscale stops (WantRunning off) but stays signed
	// in, so it comes back at once. Kept across launches by the file "pause" in the state folder.
	paused   bool
	stateDir string
	// Diagnostic: Tailscale runs during a pause to test "Accès partout", the pause staying on
	// (file kept, app still sees it paused; "probe" in the status gives the real state)
	probing bool
	// Path to the PC: direct (peer to peer) or through a Tailscale relay (DERP), bytes exchanged
	pathDirect bool
	pathRelay  string
	pathRx     int64
	pathTx     int64
	// The PC's private IPv4 addresses (its endpoints seen by Tailscale): the app finds it there on
	// the same network when Tailscale is paused or off
	pathLAN   []string
	lastError string
	logLines  []string
	// End of this device's login (Unix seconds; 0: no end, or not known). Tailscale asks to sign
	// in again then (180 days by default, unless key expiry is disabled in its console).
	keyExpiry int64
	// End of the login of the PC reached last (same units; 0: no end, or not known). Kept while
	// the PC is out of reach: a PC whose login ended is not reachable any more.
	pcExpiry int64
	// "Chercher à nouveau": look for the PC at the next turn instead of within 15 s
	findNow bool
)

func addLog(line string) {
	mu.Lock()
	defer mu.Unlock()
	logLines = append(logLines, time.Now().Format("15:04:05 ")+line)
	if len(logLines) > 40 {
		logLines = logLines[len(logLines)-40:]
	}
}

func setError(err error) {
	mu.Lock()
	lastError = err.Error()
	mu.Unlock()
	addLog("erreur : " + err.Error())
}

// MBTailscaleStart starts the node (once). dir: state folder (keeps the login), hostname: name
// of this device in Tailscale, peer: name of the PC in Tailscale, ports: range to relay.
//
//export MBTailscaleStart
func MBTailscaleStart(dir, hostname, peer *C.char, portStart, portEnd C.int) {
	mu.Lock()
	if started {
		mu.Unlock()
		return
	}
	started = true
	preferred = C.GoString(peer)
	hostName = C.GoString(hostname)
	mu.Unlock()
	go run(C.GoString(dir), C.GoString(hostname), int(portStart), int(portEnd))
}

// MBTailscaleStatus returns the state as JSON. The caller frees the string with free().
//
//export MBTailscaleStatus
func MBTailscaleStatus() *C.char {
	mu.Lock()
	defer mu.Unlock()
	st, fwd, tgt, tgtName, direct, relay := state, forwarding, targetIP, targetName, pathDirect, pathRelay
	var probe map[string]any
	if probing {
		// The app keeps seeing the pause (no relay switch, no automatic connection)
		probe = map[string]any{"state": state, "forwarding": forwarding, "target": targetIP,
			"direct": pathDirect, "relay": pathRelay}
		st, fwd, tgt, tgtName, direct, relay = "Stopped", false, "", "", false, ""
	}
	out, _ := json.Marshal(map[string]any{
		"state":      st,
		"authURL":    authURL,
		"selfIP":     selfIP,
		"target":     tgt,
		"targetName": tgtName,
		"account":    account,
		"forwarding": fwd,
		"paused":     paused,
		"probe":      probe,
		"direct":     direct,
		"relay":      relay,
		"rx":         pathRx,
		"tx":         pathTx,
		"lan":        pathLAN,
		"error":      lastError,
		"log":        logLines,
		"expiry":     keyExpiry,
		"pcExpiry":   pcExpiry,
	})
	return C.CString(string(out))
}

// MBTailscaleLogout signs this device out of Tailscale (the relay stops reaching the PC).
// Blocks up to 10 s; call it off the main thread.
//
//export MBTailscaleLogout
func MBTailscaleLogout() {
	mu.Lock()
	s := server
	mu.Unlock()
	if s == nil {
		return
	}
	lc, err := s.LocalClient()
	if err != nil {
		setError(err)
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := lc.Logout(ctx); err != nil {
		setError(err)
		return
	}
	mu.Lock()
	loggedOut = true
	forwarding = false
	targetIP, targetName, account, authURL = "", "", "", ""
	keyExpiry = 0
	pcExpiry = 0
	state = "NeedsLogin"
	// Signed out: a pause means nothing any more; at the next login it is on
	paused = false
	probing = false
	dir := stateDir
	mu.Unlock()
	if dir != "" {
		os.Remove(filepath.Join(dir, "pause"))
	}
	addLog("déconnecté de Tailscale")
	nativeRoutes.SetPeers(nil)
}

// MBTailscaleSearch looks for the PC again at once ("Chercher à nouveau"), instead of at the next
// search (every 15 s while none answers). Returns at once.
//
//export MBTailscaleSearch
func MBTailscaleSearch() {
	mu.Lock()
	findNow = true
	mu.Unlock()
	addLog("recherche du PC demandée")
}

// MBTailscaleSuspend stops Tailscale without signing out ("Accès partout" off): the PCs are then
// reachable on the same network only. Returns at once; the state follows in the status.
//
//export MBTailscaleSuspend
func MBTailscaleSuspend() {
	mu.Lock()
	s := server
	paused = true
	probing = false
	forwarding = false
	targetIP, targetName = "", ""
	dir := stateDir
	mu.Unlock()
	if dir != "" {
		os.WriteFile(filepath.Join(dir, "pause"), []byte("1"), 0o600)
	}
	addLog("accès partout suspendu")
	nativeRoutes.SetPeers(nil)
	if s != nil {
		go setWantRunning(s, false)
	}
}

// MBTailscaleResume starts Tailscale again after a pause, without a new login. Returns at once.
//
//export MBTailscaleResume
func MBTailscaleResume() {
	mu.Lock()
	s := server
	paused = false
	probing = false
	dir := stateDir
	mu.Unlock()
	if dir != "" {
		os.Remove(filepath.Join(dir, "pause"))
	}
	addLog("accès partout repris")
	if s != nil {
		go setWantRunning(s, true)
	}
}

// MBTailscaleProbe (diagnostic) runs Tailscale during a pause without lifting it, so that
// "Accès partout" can be tested; on=0 stops it again if the pause is still chosen. Returns 1 when
// a probe started. Blocks up to 10 s; call it off the main thread.
//
//export MBTailscaleProbe
func MBTailscaleProbe(on C.int) C.int {
	mu.Lock()
	s := server
	if on != 0 {
		if s == nil || !paused || probing {
			mu.Unlock()
			return 0
		}
		probing = true
		mu.Unlock()
		addLog("diagnostic : accès partout testé pendant la pause")
		setWantRunning(s, true)
		return 1
	}
	if !probing {
		mu.Unlock()
		return 0
	}
	probing = false
	stillPaused := paused
	if stillPaused {
		forwarding = false
		targetIP, targetName = "", ""
	}
	mu.Unlock()
	if stillPaused && s != nil {
		nativeRoutes.SetPeers(nil)
		setWantRunning(s, false)
		addLog("diagnostic terminé : accès partout de nouveau en pause")
	}
	return 0
}

func setWantRunning(s *tsnet.Server, on bool) {
	lc, err := s.LocalClient()
	if err != nil {
		setError(err)
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if _, err := lc.EditPrefs(ctx, &ipn.MaskedPrefs{Prefs: ipn.Prefs{WantRunning: on}, WantRunningSet: true}); err != nil {
		setError(err)
	}
}

// MBTailscaleLogin asks Tailscale for a fresh login link and returns it (empty when already
// connected). A link is tied to its login attempt: after a failed attempt (wrong account), the
// old link keeps showing the same error page. Each attempt first starts the node again with its
// full settings, like "tailscale up": a sign-out leaves Tailscale with blank settings, and the
// node then signed in without this device's name. Then a new interactive login (4 s to give a
// new link); if the link does not change, the pending attempt is dropped (logout of a node that
// is not logged in) and a clean one is started. Blocks for a few seconds (up to 12 s waiting for
// the link); call it off the main thread. The caller frees the string with free().
//
//export MBTailscaleLogin
func MBTailscaleLogin() *C.char {
	mu.Lock()
	s := server
	old := authURL
	name := hostName
	mu.Unlock()
	if s == nil {
		return C.CString(old)
	}
	lc, err := s.LocalClient()
	if err != nil {
		setError(err)
		return C.CString(old)
	}
	// Already connected: starting the node again would cut the relay. Extending a login goes
	// through MBTailscaleRenew.
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	st, err := lc.StatusWithoutPeers(ctx)
	cancel()
	if err == nil && st.BackendState == "Running" {
		return C.CString("")
	}
	wait := func(d time.Duration, differentFrom string) (string, bool) {
		ctx, cancel := context.WithTimeout(context.Background(), d)
		defer cancel()
		for ctx.Err() == nil {
			st, err := lc.StatusWithoutPeers(ctx)
			if err == nil {
				if st.BackendState == "Running" {
					return "", true
				}
				if st.AuthURL != "" && st.AuthURL != differentFrom {
					return st.AuthURL, true
				}
			}
			time.Sleep(200 * time.Millisecond)
		}
		return "", false
	}
	start := func() {
		// The settings tsnet gives at launch (Hostname, WantRunning, ControlURL, RunWebClient)
		prefs := ipn.NewPrefs()
		prefs.Hostname = name
		prefs.WantRunning = true
		prefs.ControlURL = ipn.DefaultControlURL
		prefs.RunWebClient = false
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		err := lc.Start(ctx, ipn.Options{UpdatePrefs: prefs})
		cancel()
		if err != nil {
			setError(fmt.Errorf("connexion : %w", err))
			return
		}
		ctx, cancel = context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		if err := lc.StartLoginInteractive(ctx); err != nil {
			addLog("connexion : " + err.Error())
		}
	}

	start()
	url, ok := wait(4*time.Second, old)
	if !ok {
		addLog("lien inchangé : nouvelle tentative de connexion")
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		if err := lc.Logout(ctx); err != nil {
			addLog("abandon de la tentative : " + err.Error())
		}
		cancel()
		start()
		url, ok = wait(8*time.Second, "")
	}
	if !ok {
		return C.CString(old)
	}
	if url != "" {
		mu.Lock()
		authURL = url
		mu.Unlock()
		addLog("nouveau lien de connexion")
	}
	return C.CString(url)
}

// MBTailscaleRenew extends this device's login before Tailscale ends it ("Prolonger"), like
// "tailscale up --force-reauth": an interactive login on the running node. The node keeps running
// on its current key until the account confirms on the returned link (seamless key renewal,
// Tailscale 1.90 and later: connections go on), then the new end shows in "expiry". Empty when no
// link came: Tailscale not running (during a pause, run it first: MBTailscaleProbe), no network.
// The link holds a temporary key: never logged. Blocks up to 12 s; call it off the main thread.
// The caller frees the string with free().
//
//export MBTailscaleRenew
func MBTailscaleRenew() *C.char {
	mu.Lock()
	s := server
	mu.Unlock()
	if s == nil {
		return C.CString("")
	}
	lc, err := s.LocalClient()
	if err != nil {
		setError(err)
		return C.CString("")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
	defer cancel()
	// A probe started during a pause takes a moment to run
	for ctx.Err() == nil {
		st, err := lc.StatusWithoutPeers(ctx)
		if err == nil && st.BackendState == "Running" {
			break
		}
		time.Sleep(200 * time.Millisecond)
	}
	if ctx.Err() != nil {
		addLog("prolongation : Tailscale ne tourne pas")
		return C.CString("")
	}
	if err := lc.StartLoginInteractive(ctx); err != nil {
		addLog("prolongation : " + err.Error())
		return C.CString("")
	}
	for ctx.Err() == nil {
		st, err := lc.StatusWithoutPeers(ctx)
		if err == nil && st.AuthURL != "" {
			mu.Lock()
			authURL = st.AuthURL
			mu.Unlock()
			addLog("lien de prolongation")
			return C.CString(st.AuthURL)
		}
		time.Sleep(200 * time.Millisecond)
	}
	addLog("prolongation : pas de lien de Tailscale")
	return C.CString("")
}

// Both profiles share TCP base - 3 (Accio) and UDP base + 9 (native QUIC/media).
// Historical ports stay available until the saved profile has migrated.
var relayPorts = func() []int {
	var ports []int
	for _, base := range []int{47989, 48989} {
		for _, off := range []int{-5, -3, 0, 9, 10, 11, 13, 21} {
			ports = append(ports, base+off)
		}
	}
	return ports
}()

func run(dir string, hostname string, _ int, _ int) {
	// The log upload is left out at build time (tag ts_omit_logtail): tsnet ignores this variable.
	// It still tells Tailscale's servers that this node uploads no logs, and keeps network flow
	// logs off.
	os.Setenv("TS_NO_LOGS_NO_SUPPORT", "true")
	// iOS allows 256 open files by default; the relay and Tailscale need more
	var lim syscall.Rlimit
	if syscall.Getrlimit(syscall.RLIMIT_NOFILE, &lim) == nil && lim.Cur < 4096 {
		lim.Cur = 4096
		if lim.Max < lim.Cur {
			lim.Cur = lim.Max
		}
		syscall.Setrlimit(syscall.RLIMIT_NOFILE, &lim)
	}
	if err := os.MkdirAll(dir, 0o700); err != nil {
		setError(err)
		return
	}
	_, pauseErr := os.Stat(filepath.Join(dir, "pause"))
	mu.Lock()
	stateDir = dir
	if pauseErr == nil {
		paused = true
	}
	mu.Unlock()
	s := &tsnet.Server{
		Dir:      dir,
		Hostname: hostname,
		Logf:     func(string, ...any) {}, // tsnet is very talkative; our own log is enough
		// tsnet's messages for the user carry the login link (every 5 s while signing in) and
		// file paths; the log goes into the diagnostic report. None is kept: the bridge logs
		// what is useful itself.
		UserLogf: func(string, ...any) {},
	}
	mu.Lock()
	server = s
	mu.Unlock()
	if err := s.Start(); err != nil {
		setError(err)
		return
	}
	lc, err := s.LocalClient()
	if err != nil {
		setError(err)
		return
	}
	addLog("nœud Tailscale démarré")
	// tsnet always starts running: a pause chosen before is applied again
	mu.Lock()
	keepPaused := paused
	mu.Unlock()
	if keepPaused {
		setWantRunning(s, false)
		addLog("accès partout toujours suspendu")
	}

	// Local ports open at once: a request made while Tailscale is still starting waits for the
	// PC (waitTarget) instead of failing, so the app finds the PC as soon as the tailnet is up
	if err := startForwarders(s, relayPorts); err != nil {
		setError(err)
	}
	// Last PC found: taken again at once if it is online, without probing its ports
	cacheFile := filepath.Join(dir, "pc-cible")
	cached := ""
	if b, err := os.ReadFile(cacheFile); err == nil {
		cached = strings.TrimSpace(string(b))
	}

	var lastProbe time.Time
	for {
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		st, err := lc.Status(ctx)
		cancel()
		if err != nil {
			setError(err)
			time.Sleep(2 * time.Second)
			continue
		}
		mu.Lock()
		state = st.BackendState
		authURL = st.AuthURL
		if st.BackendState == "Running" {
			loggedOut = false
		}
		if st.Self != nil && len(st.Self.TailscaleIPs) > 0 {
			selfIP = st.Self.TailscaleIPs[0].String()
		}
		// The account stays known during a pause (Tailscale stopped, still signed in)
		if st.Self != nil {
			if u, ok := st.User[st.Self.UserID]; ok {
				account = u.LoginName
			}
			if st.Self.KeyExpiry != nil {
				keyExpiry = st.Self.KeyExpiry.Unix()
			} else if st.BackendState == "Running" {
				keyExpiry = 0 // expiry disabled for this device
			}
		}
		current := targetIP
		force := findNow
		findNow = false
		isPaused := paused && !probing
		mu.Unlock()
		updateNativePeers(st)

		if st.BackendState == "Running" && !isPaused {
			if current == "" && cached != "" {
				if name, online := peerInfo(st, cached); online {
					mu.Lock()
					targetIP, targetName = cached, name
					lastError = ""
					mu.Unlock()
					current = cached
					addLog("PC retrouvé : " + name)
				}
			}
			// Keep the current PC while it is online; otherwise look again (every 15 s)
			if current == "" || !peerOnline(st, current) {
				if time.Since(lastProbe) > 15*time.Second || current != "" || force {
					lastProbe = time.Now()
					ip, name := findTarget(s, st)
					mu.Lock()
					targetIP, targetName = ip, name
					if ip == "" {
						lastError = "Aucun PC trouvé"
					} else {
						lastError = ""
					}
					mu.Unlock()
					if ip != "" {
						addLog("PC trouvé : " + name)
						cached = ip
						os.WriteFile(cacheFile, []byte(ip), 0o600)
					}
				}
			}
		}

		mu.Lock()
		pathDirect, pathRelay, pathRx, pathTx = false, "", 0, 0
		pathLAN = nil
		for _, p := range st.Peer {
			for _, a := range p.TailscaleIPs {
				if targetIP != "" && a.String() == targetIP {
					pathDirect = p.CurAddr != ""
					pathRelay = p.Relay
					pathRx, pathTx = p.RxBytes, p.TxBytes
					pathLAN = privateEndpoints(append([]string{p.CurAddr}, p.Addrs...))
					if p.KeyExpiry != nil {
						pcExpiry = p.KeyExpiry.Unix()
					} else {
						pcExpiry = 0 // expiry disabled for the PC
					}
				}
			}
		}
		ready := st.BackendState == "Running" && targetIP != "" && !(paused && !probing)
		justReady := ready && !forwarding
		forwarding = ready
		mu.Unlock()
		// addLog takes mu itself: never call it while mu is held (Go mutexes are not
		// reentrant; build 46 froze the relay for good this way)
		if justReady {
			addLog("relais actif")
		}

		// Fast while starting, then every 2 s (also while waiting for a login: nothing to rush)
		if ready || isPaused || st.BackendState == "NeedsLogin" || st.BackendState == "Stopped" {
			time.Sleep(2 * time.Second)
		} else {
			time.Sleep(300 * time.Millisecond)
		}
	}
}

func peerInfo(st *ipnstate.Status, ip string) (string, bool) {
	for _, p := range st.Peer {
		for _, a := range p.TailscaleIPs {
			if a.String() == ip {
				return p.HostName, p.Online
			}
		}
	}
	return "", false
}

// The PC address for a port, waiting up to 12 s while Tailscale starts (not when it needs a
// login: then it fails at once)
func waitTarget(port int) (string, bool) {
	deadline := time.Now().Add(12 * time.Second)
	for {
		mu.Lock()
		ip, st, out, off := targetIP, state, loggedOut, paused && !probing
		mu.Unlock()
		if ip != "" && !off {
			return net.JoinHostPort(ip, strconv.Itoa(port)), true
		}
		if st == "NeedsLogin" || out || off || time.Now().After(deadline) {
			return "", false
		}
		time.Sleep(100 * time.Millisecond)
	}
}

// Private IPv4 addresses (10/8, 172.16/12, 192.168/16) among Tailscale endpoints ("ip:port"),
// without duplicates, in order
func privateEndpoints(endpoints []string) []string {
	var out []string
	seen := map[string]bool{}
	for _, ep := range endpoints {
		host, _, err := net.SplitHostPort(ep)
		if err != nil {
			continue
		}
		ip, err := netip.ParseAddr(host)
		if err != nil || !ip.Is4() || !ip.IsPrivate() || seen[host] {
			continue
		}
		seen[host] = true
		out = append(out, host)
	}
	return out
}

func peerOnline(st *ipnstate.Status, ip string) bool {
	for _, p := range st.Peer {
		for _, a := range p.TailscaleIPs {
			if a.String() == ip {
				return p.Online
			}
		}
	}
	return false
}

// The PC: preferred name first if given, then any online computer (not a phone or tablet) of
// the account that answers on a Sunshine HTTP port.
func findTarget(s *tsnet.Server, st *ipnstate.Status) (string, string) {
	type cand struct{ ip, name string }
	var first, rest []cand
	for _, p := range st.Peer {
		if !p.Online {
			continue
		}
		osName := strings.ToLower(p.OS)
		if osName == "ios" || osName == "android" {
			continue
		}
		ip := ""
		for _, a := range p.TailscaleIPs {
			if a.Is4() {
				ip = a.String()
			}
		}
		if ip == "" {
			continue
		}
		c := cand{ip, p.HostName}
		mu.Lock()
		pref := strings.ToLower(preferred)
		mu.Unlock()
		if pref != "" && strings.ToLower(p.HostName) == pref {
			first = append(first, c)
		} else {
			rest = append(rest, c)
		}
	}
	for _, c := range append(first, rest...) {
		// Native hosts expose no GameStream HTTP endpoint. Mutual TLS and the pinned
		// certificate are checked by the app after this reachability probe.
		ports := append(nativeRoutes.ControlPorts(c.ip), 48986, 47986, 48989, 47989)
		for _, port := range ports {
			ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
			conn, err := s.Dial(ctx, "tcp", net.JoinHostPort(c.ip, strconv.Itoa(port)))
			cancel()
			if err == nil {
				conn.Close()
				return c.ip, c.name
			}
		}
	}
	return "", ""
}

func currentTarget(port int) string {
	mu.Lock()
	defer mu.Unlock()
	return net.JoinHostPort(targetIP, strconv.Itoa(port))
}

func startForwarders(s *tsnet.Server, ports []int) error {
	for _, port := range ports {
		ln, err := net.Listen("tcp", "127.0.0.1:"+strconv.Itoa(port))
		if err != nil {
			return fmt.Errorf("port TCP %d : %w", port, err)
		}
		go serveTCP(s, ln, port)
		pc, err := net.ListenPacket("udp", "127.0.0.1:"+strconv.Itoa(port))
		if err != nil {
			return fmt.Errorf("port UDP %d : %w", port, err)
		}
		go serveUDP(s, pc, port)
	}
	return nil
}

func serveTCP(s *tsnet.Server, ln net.Listener, port int) {
	for {
		c, err := ln.Accept()
		if err != nil {
			setError(err)
			time.Sleep(time.Second)
			continue
		}
		go func(c net.Conn) {
			defer c.Close()
			target, ok := waitTarget(port)
			if !ok {
				return
			}
			ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
			rc, err := s.Dial(ctx, "tcp", target)
			cancel()
			if err != nil {
				addLog(fmt.Sprintf("TCP %d : %v", port, err))
				return
			}
			defer rc.Close()
			done := make(chan struct{}, 2)
			go func() { io.Copy(rc, c); closeWrite(rc); done <- struct{}{} }()
			go func() { io.Copy(c, rc); closeWrite(c); done <- struct{}{} }()
			<-done
			<-done
		}(c)
	}
}

func closeWrite(c net.Conn) {
	if cw, ok := c.(interface{ CloseWrite() error }); ok {
		cw.CloseWrite()
	}
}

// UDP: one tailnet "connection" per local client address (video, audio, control each use
// their own socket), like a small NAT. Idle sessions close after 60 s.
func serveUDP(s *tsnet.Server, pc net.PacketConn, port int) {
	var smu sync.Mutex
	sessions := map[string]net.Conn{}
	buf := make([]byte, 65535)
	for {
		n, addr, err := pc.ReadFrom(buf)
		if err != nil {
			setError(err)
			time.Sleep(time.Second)
			continue
		}
		key := addr.String()
		smu.Lock()
		rc := sessions[key]
		smu.Unlock()
		if rc == nil {
			mu.Lock()
			noTarget := targetIP == ""
			mu.Unlock()
			if noTarget {
				continue // not ready yet: Moonlight sends again
			}
			ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
			rc, err = s.Dial(ctx, "udp", currentTarget(port))
			cancel()
			if err != nil {
				addLog(fmt.Sprintf("UDP %d : %v", port, err))
				continue
			}
			smu.Lock()
			sessions[key] = rc
			smu.Unlock()
			go func(rc net.Conn, addr net.Addr, key string) {
				defer func() {
					rc.Close()
					smu.Lock()
					delete(sessions, key)
					smu.Unlock()
				}()
				b := make([]byte, 65535)
				for {
					rc.SetReadDeadline(time.Now().Add(60 * time.Second))
					m, err := rc.Read(b)
					if err != nil {
						var ne net.Error
						if !(errors.As(err, &ne) && ne.Timeout()) {
							addLog(fmt.Sprintf("UDP %d : %v", port, err))
						}
						return
					}
					pc.WriteTo(b[:m], addr)
				}
			}(rc, addr, key)
		}
		if _, err := rc.Write(buf[:n]); err != nil {
			addLog(fmt.Sprintf("UDP %d envoi : %v", port, err))
		}
	}
}

func main() {}
