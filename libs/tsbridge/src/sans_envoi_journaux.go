//go:build !ts_omit_logtail

package main

// Without the ts_omit_logtail tag, tsnet uploads its logs to Tailscale's servers (log.tailscale.com),
// the login link included: in tailscale.com v1.106.1, tsnet.Server.startLogger ignores
// TS_NO_LOGS_NO_SUPPORT. This file stops any build without the tag:
//
//	go build -tags ts_omit_logtail -buildmode=c-archive
//	go vet -tags ts_omit_logtail
var _ = compilerAvecTsOmitLogtail
