// Package vnecore owns one Xray runtime and a TUN that survives outbound changes.
package vnecore

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	_ "github.com/xtls/xray-core/app/dispatcher"
	_ "github.com/xtls/xray-core/app/dns"
	_ "github.com/xtls/xray-core/app/log"
	_ "github.com/xtls/xray-core/app/policy"
	_ "github.com/xtls/xray-core/app/proxyman/inbound"
	_ "github.com/xtls/xray-core/app/proxyman/outbound"
	_ "github.com/xtls/xray-core/app/router"
	_ "github.com/xtls/xray-core/app/stats"
	"github.com/xtls/xray-core/common"
	xnet "github.com/xtls/xray-core/common/net"
	"github.com/xtls/xray-core/common/session"
	"github.com/xtls/xray-core/core"
	"github.com/xtls/xray-core/features/outbound"
	"github.com/xtls/xray-core/features/stats"
	"github.com/xtls/xray-core/infra/conf/serial"
	_ "github.com/xtls/xray-core/proxy/blackhole"
	_ "github.com/xtls/xray-core/proxy/freedom"
	_ "github.com/xtls/xray-core/proxy/hysteria"
	_ "github.com/xtls/xray-core/proxy/tun"
	_ "github.com/xtls/xray-core/proxy/vless/outbound"
	"github.com/xtls/xray-core/transport"
	"github.com/xtls/xray-core/transport/internet"
	_ "github.com/xtls/xray-core/transport/internet/hysteria"
	_ "github.com/xtls/xray-core/transport/internet/reality"
	_ "github.com/xtls/xray-core/transport/internet/splithttp"
	_ "github.com/xtls/xray-core/transport/internet/tagged/taggedimpl"
	_ "github.com/xtls/xray-core/transport/internet/tcp"
	_ "github.com/xtls/xray-core/transport/internet/tls"
)

type Protector interface{ Protect(fd int64) bool }

var protectMu sync.RWMutex
var protector Protector
var setupOnce sync.Once

// SetProtector must be called before any Android socket is opened. Both TCP
// dialers and QUIC/UDP listeners use VpnService.protect, failing closed on error.
func SetProtector(p Protector) {
	protectMu.Lock()
	protector = p
	protectMu.Unlock()
	setupOnce.Do(func() {
		ctl := func(network, address string, c syscall.RawConn) error {
			protectMu.RLock()
			p := protector
			protectMu.RUnlock()
			if p == nil {
				return nil
			}
			ok := false
			if err := c.Control(func(fd uintptr) { ok = p.Protect(int64(fd)) }); err != nil {
				return err
			}
			if !ok {
				return errors.New("socket protection failed")
			}
			return nil
		}
		_ = internet.RegisterDialerController(ctl)
		_ = internet.RegisterListenerController(ctl)
	})
}

type candidate struct {
	ID       string         `json:"id"`
	Country  string         `json:"country"`
	Protocol string         `json:"protocol"`
	Outbound map[string]any `json:"outbound"`
}
type request struct {
	candidate
	Fallbacks     []candidate `json:"fallbacks"`
	DirectDomains []string    `json:"directDomains"`
	DirectIPs     []string    `json:"directIPs"`
	TunFD         int         `json:"tunFd"`
}
type snapshot struct {
	OK          bool   `json:"ok"`
	Status      string `json:"status"`
	Error       string `json:"error,omitempty"`
	ID          string `json:"id,omitempty"`
	Protocol    string `json:"protocol,omitempty"`
	Country     string `json:"country,omitempty"`
	ExitCountry string `json:"exitCountry,omitempty"`
	LatencyMs   int64  `json:"latencyMs"`
	Up          int64  `json:"up"`
	Down        int64  `json:"down"`
	Since       int64  `json:"since"`
	KillSwitch  bool   `json:"killSwitch"`
}

var mu sync.Mutex
var running *core.Instance
var current request
var snap = snapshot{OK: true, Status: "stopped"}
var generation uint64
var published atomic.Value
var interrupted atomic.Bool
var cancelMu sync.Mutex
var activeCancel context.CancelFunc

func publish() {
	if running != nil {
		sm := running.GetFeature(stats.ManagerType()).(stats.Manager)
		if c := sm.GetCounter("outbound>>>proxy>>>traffic>>>uplink"); c != nil {
			snap.Up = c.Value()
		}
		if c := sm.GetCounter("outbound>>>proxy>>>traffic>>>downlink"); c != nil {
			snap.Down = c.Value()
		}
	}
	b, _ := json.Marshal(snap)
	published.Store(string(b))
}
func init() { publish() }
func interrupt() {
	interrupted.Store(true)
	cancelMu.Lock()
	if activeCancel != nil {
		activeCancel()
	}
	cancelMu.Unlock()
}

func validate(c candidate) error {
	if c.ID == "" || len(c.Country) != 2 || len(c.Outbound) == 0 {
		return errors.New("invalid profile")
	}
	protocol, _ := c.Outbound["protocol"].(string)
	if protocol != "vless" && protocol != "hysteria" {
		return errors.New("unsupported protocol")
	}
	for _, key := range []string{"proxySettings", "sendThrough", "mux"} {
		if _, ok := c.Outbound[key]; ok {
			return errors.New("unsafe outbound option")
		}
	}
	stream, ok := c.Outbound["streamSettings"].(map[string]any)
	if !ok {
		return errors.New("encrypted transport is required")
	}
	security, _ := stream["security"].(string)
	if security != "reality" && security != "tls" {
		return errors.New("encrypted transport is required")
	}
	if _, ok := stream["sockopt"]; ok {
		return errors.New("custom socket options are not allowed")
	}
	for _, name := range []string{"tlsSettings", "realitySettings"} {
		if v, ok := stream[name].(map[string]any); ok {
			if v["allowInsecure"] == true {
				return errors.New("insecure TLS is not allowed")
			}
			for _, k := range []string{"keyLog", "masterKeyLog"} {
				if _, ok := v[k]; ok {
					return errors.New("file access is not allowed")
				}
			}
			if certs, ok := v["certificates"].([]any); ok {
				for _, raw := range certs {
					cert, ok := raw.(map[string]any)
					if !ok || cert["usage"] != "verify" || cert["certificateFile"] != nil || cert["keyFile"] != nil || cert["key"] != nil {
						return errors.New("only inline verification certificates are allowed")
					}
				}
			}
		}
	}
	return nil
}

func config(r request, tun bool) ([]byte, error) {
	rules := []any{
		map[string]any{"type": "field", "inboundTag": []string{"health"}, "outboundTag": "proxy"},
		map[string]any{"type": "field", "port": "53", "outboundTag": "proxy"},
	}
	if len(r.DirectDomains) > 0 {
		rules = append(rules, map[string]any{"type": "field", "domain": r.DirectDomains, "outboundTag": "direct"})
	}
	if len(r.DirectIPs) > 0 {
		rules = append(rules, map[string]any{"type": "field", "ip": r.DirectIPs, "outboundTag": "direct"})
	}
	rules = append(rules, map[string]any{"type": "field", "network": "tcp,udp", "outboundTag": "proxy"})
	// The default is ALWAYS blackhole. A removed/missing proxy must never fall
	// through to freedom while changing the outbound handler.
	out := []any{map[string]any{"tag": "block", "protocol": "blackhole"}, map[string]any{"tag": "proxy", "protocol": "blackhole"}, map[string]any{"tag": "direct", "protocol": "freedom", "settings": map[string]any{"domainStrategy": "UseIP"}}}
	cfg := map[string]any{
		"log":       map[string]any{"loglevel": "none", "access": "none", "error": "none"},
		"outbounds": out, "routing": map[string]any{"domainStrategy": "AsIs", "rules": rules},
		"dns":   map[string]any{"servers": []string{"1.1.1.1", "1.0.0.1"}},
		"stats": map[string]any{}, "policy": map[string]any{"system": map[string]any{"statsOutboundUplink": true, "statsOutboundDownlink": true}},
	}
	if tun {
		cfg["inbounds"] = []any{map[string]any{"tag": "vne-tun", "protocol": "tun", "settings": tunSettings(), "sniffing": map[string]any{"enabled": true, "destOverride": []string{"http", "tls", "quic"}, "routeOnly": true}}}
	}
	return json.Marshal(cfg)
}
func newInstance(r request, tun bool) (*core.Instance, error) {
	b, err := config(r, tun)
	if err != nil {
		return nil, err
	}
	pb, err := serial.LoadJSONConfig(bytes.NewReader(b))
	if err != nil {
		return nil, err
	}
	v, err := core.New(pb)
	if err != nil {
		return nil, err
	}
	if err = v.Start(); err != nil {
		_ = v.Close()
		return nil, err
	}
	return v, nil
}
func replace(v *core.Instance, c candidate) error {
	if err := validate(c); err != nil {
		return err
	}
	ob := make(map[string]any, len(c.Outbound)+1)
	for k, val := range c.Outbound {
		ob[k] = val
	}
	ob["tag"] = "proxy"
	b, err := json.Marshal(map[string]any{"outbounds": []any{ob}})
	if err != nil {
		return err
	}
	cfg, err := serial.LoadJSONConfig(bytes.NewReader(b))
	if err != nil {
		return err
	}
	manager := v.GetFeature(outbound.ManagerType()).(outbound.Manager)
	old := manager.GetHandler("proxy")
	if err = manager.RemoveHandler(context.Background(), "proxy"); err != nil {
		return err
	}
	if old != nil {
		_ = old.Close()
	}
	raw, err := core.CreateObject(v, cfg.Outbound[0])
	if err != nil {
		return err
	}
	h, ok := raw.(outbound.Handler)
	if !ok {
		return errors.New("invalid outbound handler")
	}
	tracked := &trackedHandler{Handler: h, active: make(map[uint64]context.CancelFunc)}
	if err := manager.AddHandler(context.Background(), tracked); err != nil {
		_ = tracked.Close()
		return err
	}
	return nil
}

// Xray's manager removes a handler from its map without ending existing
// streams. Track their contexts so a country/protocol switch also stops old
// flows and does not leave detached connections alive after disconnect.
type trackedHandler struct {
	outbound.Handler
	mutex  sync.Mutex
	closed bool
	next   uint64
	active map[uint64]context.CancelFunc
}

func (h *trackedHandler) Dispatch(ctx context.Context, link *transport.Link) {
	ctx, cancel := context.WithCancel(ctx)
	h.mutex.Lock()
	if h.closed {
		h.mutex.Unlock()
		cancel()
		common.Close(link.Writer)
		common.Interrupt(link.Reader)
		return
	}
	h.next++
	id := h.next
	h.active[id] = cancel
	h.mutex.Unlock()
	defer func() { cancel(); h.mutex.Lock(); delete(h.active, id); h.mutex.Unlock() }()
	h.Handler.Dispatch(ctx, link)
}
func (h *trackedHandler) Close() error {
	h.mutex.Lock()
	if h.closed {
		h.mutex.Unlock()
		return nil
	}
	h.closed = true
	for _, cancel := range h.active {
		cancel()
	}
	h.mutex.Unlock()
	return h.Handler.Close()
}
func guard(v *core.Instance) {
	// Removing the proxy makes both explicit routes and the default fail closed.
	manager := v.GetFeature(outbound.ManagerType()).(outbound.Manager)
	old := manager.GetHandler("proxy")
	_ = manager.RemoveHandler(context.Background(), "proxy")
	if old != nil {
		_ = old.Close()
	}
}

// check measures real TLS+HTTP data through the encrypted outbound, never a
// direct TCP ping or an unauthenticated local SOCKS port. TLS is verified.
func check(v *core.Instance, full ...bool) (int64, error) {
	ms, _, err := checkExit(v, full...)
	return ms, err
}

// checkExit also returns the exit country reported by the trace endpoint (loc=).
func checkExit(v *core.Instance, full ...bool) (int64, string, error) {
	transfer := len(full) > 0 && full[0]
	timeout := 8 * time.Second
	if transfer {
		timeout = 14 * time.Second
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	cancelMu.Lock()
	activeCancel = cancel
	cancelMu.Unlock()
	defer func() { cancelMu.Lock(); activeCancel = nil; cancelMu.Unlock() }()
	ctx = session.ContextWithInbound(ctx, &session.Inbound{Tag: "health"})
	tr := &http.Transport{Proxy: nil, DisableKeepAlives: true, DialContext: func(c context.Context, network, address string) (net.Conn, error) {
		dest, err := xnet.ParseDestination("tcp:" + address)
		if err != nil {
			return nil, err
		}
		return core.Dial(c, v, dest)
	}}
	defer tr.CloseIdleConnections()
	client := &http.Client{Transport: tr, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	get := func(url string, limit int64) ([]byte, error) {
		req, _ := http.NewRequestWithContext(ctx, "GET", url, nil)
		res, err := client.Do(req)
		if err != nil {
			return nil, err
		}
		defer res.Body.Close()
		b, err := io.ReadAll(io.LimitReader(res.Body, limit))
		if err != nil {
			return nil, err
		}
		if res.StatusCode != 200 {
			return nil, errors.New("tunnel check failed")
		}
		return b, nil
	}
	started := time.Now()
	b, err := get("https://1.1.1.1/cdn-cgi/trace", 4096)
	if err != nil || !bytes.Contains(b, []byte("ip=")) {
		return 0, "", errors.New("tunnel check failed")
	}
	ms := time.Since(started).Milliseconds()
	loc := traceCountry(b)
	if transfer {
		// A fresh connection must carry 128 KiB: catches DPI that freezes a flow
		// after the first ~16-33 KB while short requests still pass.
		d, err := get("https://speed.cloudflare.com/__down?bytes=131072", 131073)
		if err != nil || len(d) != 131072 {
			return 0, loc, errors.New("tunnel check failed")
		}
	}
	return ms, loc, nil
}

// traceCountry extracts loc=XX from a cdn-cgi/trace body (lowercase, "" if absent).
func traceCountry(b []byte) string {
	for _, line := range strings.Split(string(b), "\n") {
		if v, ok := strings.CutPrefix(strings.TrimSpace(line), "loc="); ok && len(v) == 2 {
			return strings.ToLower(v)
		}
	}
	return ""
}

// exitMatches: the real exit country must equal the selected country (D-018).
func exitMatches(c candidate, loc string) bool {
	return loc != "" && strings.EqualFold(loc, c.Country)
}

// suspectStall: traffic is being sent but almost nothing comes back over two
// health intervals — typical of a frozen flow. Triggers an immediate full check.
func suspectStall(upDelta, downDelta int64) bool {
	return upDelta >= 32*1024 && downDelta < 16*1024 && downDelta*4 < upDelta
}

// looksThrottled: requests leave but almost nothing comes back, and it is not a
// bulk upload (a large upload legitimately receives little). Two such 15 s
// periods in a row mean the network freezes long-lived flows even though fresh
// health checks pass (seen with UDP on Russian ISPs): switch protocol anyway.
func looksThrottled(upDelta, downDelta int64) bool {
	return suspectStall(upDelta, downDelta) && upDelta < 2<<20
}

// Handle has a JSON-only ABI for gomobile and the Windows named pipe service.
// Error details from Xray are deliberately not returned: they may contain keys.
func Handle(method, payload string) string {
	if method == "status" {
		return published.Load().(string)
	}
	if method == "stop" || method == "start" || method == "switchTo" {
		interrupt()
	}
	mu.Lock()
	interrupted.Store(false)
	defer mu.Unlock()
	defer publish()
	fail := func(message string) string {
		b, _ := json.Marshal(map[string]any{"ok": false, "error": message})
		return string(b)
	}
	var r request
	if method == "probe" || method == "start" || method == "switchTo" {
		if len(payload) > 1024*1024 || json.Unmarshal([]byte(payload), &r) != nil {
			return fail("Некорректный профиль")
		}
		if err := validate(r.candidate); err != nil {
			return fail("Профиль не поддерживается или небезопасен")
		}
		for _, c := range r.Fallbacks {
			if c.Country != r.Country || validate(c) != nil {
				return fail("Неверный резервный профиль")
			}
		}
	}
	switch method {
	case "recover":
		if running == nil {
			active, err := savedKillSwitch()
			if err != nil {
				snap.Status = "unavailable"
				snap.Error = "Не удалось проверить сохранённую защиту"
				return fail(snap.Error)
			}
			if active {
				snap = snapshot{OK: true, Status: "failed", KillSwitch: true, Error: "Служба перезапущена. Трафик заблокирован до подключения или явного отключения VPN."}
			}
		}
	case "probe":
		v, err := newInstance(r, false)
		if err != nil {
			return fail("Не удалось запустить ядро")
		}
		defer v.Close()
		if replace(v, r.candidate) != nil {
			return fail("Ядро отклонило профиль")
		}
		ms, err := check(v, true)
		if err != nil {
			return fail("Нет ответа через VPN")
		}
		b, _ := json.Marshal(map[string]any{"ok": true, "latencyMs": ms})
		return string(b)
	case "start", "switchTo":
		if running == nil {
			if err := prepareTunFD(r.TunFD); err != nil {
				return fail("Не удалось открыть VPN-интерфейс")
			}
			v, err := newInstance(r, true)
			if err != nil {
				return fail("Не удалось создать VPN-интерфейс")
			}
			running = v
			if err := enableKillSwitch(); err != nil {
				_ = running.Close()
				running = nil
				return fail("Не удалось включить Kill Switch")
			}
			snap.KillSwitch = true
			snap.Since = time.Now().UnixMilli()
			generation++
			go monitor(generation)
		} else if strings.Join(r.DirectDomains, "\n") != strings.Join(current.DirectDomains, "\n") || strings.Join(r.DirectIPs, "\n") != strings.Join(current.DirectIPs, "\n") {
			return fail("Измените маршрутизацию после отключения VPN")
		}
		current = r
		snap.Status = "starting"
		publish()
		snap.Error = ""
		if replace(running, r.candidate) != nil {
			guard(running)
			snap.Status = "failed"
			return fail("Ядро отклонило профиль")
		}
		ms, loc, err := checkExit(running, true)
		if err != nil {
			guard(running)
			snap.Status = "failed"
			return fail("Соединение не прошло проверку")
		}
		if !exitMatches(r.candidate, loc) {
			guard(running)
			snap.Status = "failed"
			return fail("Страна выхода " + strings.ToUpper(loc) + " не совпадает с выбранной " + strings.ToUpper(r.candidate.Country))
		}
		setActive(r.candidate, ms)
		snap.ExitCountry = loc
	case "stop":
		generation++
		if running != nil {
			guard(running)
			_ = running.Close()
			running = nil
		}
		if err := disableKillSwitch(); err != nil {
			snap.Status = "failed"
			snap.Error = "Не удалось снять блокировку трафика"
			return fail(snap.Error)
		}
		snap = snapshot{OK: true, Status: "stopped"}
	case "status":
	default:
		return fail("Неизвестная команда")
	}
	if running != nil {
		sm := running.GetFeature(stats.ManagerType()).(stats.Manager)
		if c := sm.GetCounter("outbound>>>proxy>>>traffic>>>uplink"); c != nil {
			snap.Up = c.Value()
		}
		if c := sm.GetCounter("outbound>>>proxy>>>traffic>>>downlink"); c != nil {
			snap.Down = c.Value()
		}
	}
	b, _ := json.Marshal(snap)
	return string(b)
}
func setActive(c candidate, ms int64) {
	snap.OK = true
	snap.Status = "running"
	snap.ID = c.ID
	snap.Protocol = c.Protocol
	snap.Country = c.Country
	snap.LatencyMs = ms
	snap.Error = ""
}
func monitor(gen uint64) {
	ticker := time.NewTicker(2 * time.Second)
	lastHealth := time.Now()
	lastFull := time.Now()
	var prevUp, prevDown int64 = -1, -1
	throttled := 0
	defer ticker.Stop()
	failures := 0
	for range ticker.C {
		mu.Lock()
		if gen != generation || running == nil {
			mu.Unlock()
			return
		}
		publish()
		if time.Since(lastHealth) < 15*time.Second {
			mu.Unlock()
			continue
		}
		lastHealth = time.Now()
		// Light check every 15 s; full 128 KiB check every 10 min or at once
		// when traffic looks frozen (sent but not received).
		full := time.Since(lastFull) >= 10*time.Minute
		if prevUp >= 0 && suspectStall(snap.Up-prevUp, snap.Down-prevDown) {
			full = true
		}
		if prevUp >= 0 && looksThrottled(snap.Up-prevUp, snap.Down-prevDown) {
			throttled++
		} else {
			throttled = 0
		}
		prevUp, prevDown = snap.Up, snap.Down
		if full {
			lastFull = time.Now()
		}
		ms, loc, err := checkExit(running, full)
		if err == nil && !exitMatches(candidate{Country: current.Country}, loc) {
			err = errors.New("exit country changed")
		}
		frozen := err == nil && throttled >= 2
		if frozen {
			err = errors.New("traffic frozen")
			throttled = 0
		}
		if err == nil {
			failures = 0
			snap.LatencyMs = ms
			publish()
			mu.Unlock()
			continue
		}
		failures++
		if full || frozen {
			failures = 2 // a failed 128 KiB transfer means a frozen tunnel: switch now
		}
		if failures < 2 {
			mu.Unlock()
			continue
		}
		snap.Status = "switching"
		publish()
		guard(running)
		// Bounded attempts, all in the originally selected country. The TUN and WFP
		// session stay alive even when every remote server has failed.
		candidates := append([]candidate{}, current.Fallbacks...)
		candidates = append(candidates, current.candidate)
		for _, c := range candidates {
			if interrupted.Load() {
				break
			}
			if c.Country != current.Country {
				continue
			}
			if replace(running, c) != nil {
				continue
			}
			if ms, loc, err := checkExit(running, true); err == nil && exitMatches(c, loc) {
				setActive(c, ms)
				snap.ExitCountry = loc
				failures = 0
				break
			}
			guard(running)
		}
		if failures > 0 {
			snap.Status = "failed"
			snap.Error = "Серверы недоступны. Трафик заблокирован."
		}
		publish()
		mu.Unlock()
	}
}
