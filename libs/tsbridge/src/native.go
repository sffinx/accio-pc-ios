package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"context"
	"encoding/json"
	"errors"
	"net"

	"mbtsbridge/nativerelay"
	"tailscale.com/ipn/ipnstate"
)

var nativeRoutes = nativerelay.New(func(ctx context.Context, network, address string) (net.Conn, error) {
	mu.Lock()
	s, stopped := server, paused && !probing || loggedOut
	mu.Unlock()
	if s == nil || stopped {
		return nil, errors.New("accès partout indisponible")
	}
	return s.Dial(ctx, network, address)
})

//export MBTailscaleNativeRoute
func MBTailscaleNativeRoute(key, ip *C.char, base C.int) C.int {
	port, err := nativeRoutes.Ensure(C.GoString(key), C.GoString(ip), int(base))
	if err != nil {
		setError(err)
		return 0
	}
	return C.int(port)
}

//export MBTailscaleNativeReady
func MBTailscaleNativeReady(key *C.char) C.int {
	if nativeRoutes.Ready(C.GoString(key)) {
		return 1
	}
	return 0
}

//export MBTailscaleNativeMediaPort
func MBTailscaleNativeMediaPort(key *C.char, base, remotePort C.int) C.int {
	return C.int(nativeRoutes.MediaPort(C.GoString(key), int(base), int(remotePort)))
}

//export MBTailscaleNativeRetain
func MBTailscaleNativeRetain(keys *C.char) {
	var names []string
	if json.Unmarshal([]byte(C.GoString(keys)), &names) != nil {
		return
	}
	keep := make(map[string]bool, len(names))
	for _, key := range names {
		keep[key] = true
	}
	nativeRoutes.Retain(keep)
}

//export MBTailscaleNativeForget
func MBTailscaleNativeForget(key *C.char) { nativeRoutes.Forget(C.GoString(key)) }

//export MBTailscaleNativeCandidates
func MBTailscaleNativeCandidates() *C.char {
	data, _ := json.Marshal(nativeRoutes.OnlinePeers())
	return C.CString(string(data))
}

//export MBTailscaleNativeProbeRoute
func MBTailscaleNativeProbeRoute(key, ip *C.char, base C.int) C.int {
	port, err := nativeRoutes.ProbeRoute(C.GoString(key), C.GoString(ip), int(base))
	if err != nil {
		return 0
	}
	return C.int(port)
}

//export MBTailscaleNativeFinishProbe
func MBTailscaleNativeFinishProbe(key *C.char, base, authenticated C.int) C.int {
	if nativeRoutes.FinishProbe(C.GoString(key), int(base), authenticated == 1) {
		return 1
	}
	return 0
}

func updateNativePeers(st *ipnstate.Status) {
	mu.Lock()
	active := st.BackendState == "Running" && !(paused && !probing) && !loggedOut
	mu.Unlock()
	peers := make(map[string]bool)
	if active {
		for _, p := range st.Peer {
			for _, ip := range p.TailscaleIPs {
				peers[ip.String()] = p.Online
			}
		}
	}
	nativeRoutes.SetPeers(peers)
}
