package vnecore

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/json"
	"encoding/pem"
	xnet "github.com/xtls/xray-core/common/net"
	"github.com/xtls/xray-core/core"
	"github.com/xtls/xray-core/infra/conf/serial"
	_ "github.com/xtls/xray-core/proxy/vless/inbound"
	"io"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func testcandidate(t *testing.T, port int, cert string) candidate {
	t.Helper()
	return candidate{ID: "local-test", Country: "de", Protocol: "realityVision", Outbound: map[string]any{
		"protocol": "vless", "settings": map[string]any{"vnext": []any{map[string]any{"address": "127.0.0.1", "port": port, "users": []any{map[string]any{"id": "ed6ea550-6fc9-4c48-bf42-df0087598701", "encryption": "none"}}}}},
		"streamSettings": map[string]any{"network": "tcp", "security": "tls", "tlsSettings": map[string]any{"serverName": "localhost", "certificates": []any{map[string]any{"usage": "verify", "certificate": []any{cert}}}}},
	}}
}
func startRaw(t *testing.T, cfg map[string]any) *core.Instance {
	t.Helper()
	b, _ := json.Marshal(cfg)
	pb, err := serial.LoadJSONConfig(bytes.NewReader(b))
	if err != nil {
		t.Fatal(err)
	}
	v, err := core.New(pb)
	if err != nil {
		t.Fatal(err)
	}
	if err = v.Start(); err != nil {
		v.Close()
		t.Fatal(err)
	}
	t.Cleanup(func() { v.Close() })
	return v
}
func TestEncryptedTransferAndFailClosedSwap(t *testing.T) {
	for _, network := range []string{"tcp", "xhttp", "hysteria"} {
		t.Run(network, func(t *testing.T) { encryptedTransfer(t, network) })
	}
}
func encryptedTransfer(t *testing.T, network string) {
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	template := &x509.Certificate{SerialNumber: big.NewInt(1), Subject: pkix.Name{CommonName: "localhost"}, DNSNames: []string{"localhost"}, IPAddresses: []net.IP{net.ParseIP("127.0.0.1")}, NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour), KeyUsage: x509.KeyUsageDigitalSignature | x509.KeyUsageKeyEncipherment | x509.KeyUsageCertSign, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}, IsCA: true, BasicConstraintsValid: true}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	cert := string(pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}))
	private := string(pem.EncodeToMemory(&pem.Block{Type: "RSA PRIVATE KEY", Bytes: x509.MarshalPKCS1PrivateKey(key)}))
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	port := listener.Addr().(*net.TCPAddr).Port
	listener.Close()
	serverConfig := map[string]any{"log": map[string]any{"loglevel": "none"}, "inbounds": []any{map[string]any{
		"listen": "127.0.0.1", "port": port, "protocol": "vless", "settings": map[string]any{"decryption": "none", "clients": []any{map[string]any{"id": "ed6ea550-6fc9-4c48-bf42-df0087598701"}}},
		"streamSettings": map[string]any{"network": "tcp", "security": "tls", "tlsSettings": map[string]any{"certificates": []any{map[string]any{"certificate": []string{cert}, "key": []string{private}}}}},
	}}, "outbounds": []any{map[string]any{"protocol": "freedom", "settings": map[string]any{"finalRules": []any{map[string]any{"action": "allow", "ip": []string{"127.0.0.0/8"}}}}}}}
	inbound := serverConfig["inbounds"].([]any)[0].(map[string]any)
	stream := inbound["streamSettings"].(map[string]any)
	stream["network"] = network
	if network == "xhttp" {
		stream["xhttpSettings"] = map[string]any{"path": "/vne"}
	}
	if network == "hysteria" {
		inbound["protocol"] = "hysteria"
		inbound["settings"] = map[string]any{"version": 2, "clients": []any{map[string]any{"auth": "local-test-password"}}}
		stream["hysteriaSettings"] = map[string]any{"version": 2}
		stream["tlsSettings"].(map[string]any)["alpn"] = []string{"h3"}
	}
	_ = startRaw(t, serverConfig)
	var hits atomic.Int32
	body := strings.Repeat("VNE-test-payload", 12000)
	origin := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		if r.URL.Path == "/stream" {
			io.WriteString(w, "live\n")
			w.(http.Flusher).Flush()
			<-r.Context().Done()
			return
		}
		io.WriteString(w, body)
	}))
	defer origin.Close()
	candidate := testcandidate(t, port, cert)
	clientStream := candidate.Outbound["streamSettings"].(map[string]any)
	clientStream["network"] = network
	if network == "xhttp" {
		candidate.Protocol = "xhttpReality"
		clientStream["xhttpSettings"] = map[string]any{"path": "/vne", "mode": "packet-up"}
	}
	if network == "hysteria" {
		candidate.Protocol = "hysteria2"
		candidate.Outbound["protocol"] = "hysteria"
		candidate.Outbound["settings"] = map[string]any{"version": 2, "address": "127.0.0.1", "port": port}
		clientStream["hysteriaSettings"] = map[string]any{"version": 2, "auth": "local-test-password"}
		clientStream["tlsSettings"].(map[string]any)["alpn"] = []string{"h3"}
	}
	// Round trip through JSON as in the actual platform ABI.
	raw, _ := json.Marshal(candidate)
	json.Unmarshal(raw, &candidate)
	if err := validate(candidate); err != nil {
		t.Fatal(err)
	}
	v, err := newInstance(request{candidate: candidate}, false)
	if err != nil {
		t.Fatal(err)
	}
	defer v.Close()
	fetch := func() ([]byte, error) {
		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		tr := &http.Transport{DisableKeepAlives: true, DialContext: func(ctx context.Context, network, address string) (net.Conn, error) {
			d, e := xnet.ParseDestination("tcp:" + address)
			if e != nil {
				return nil, e
			}
			return core.Dial(ctx, v, d)
		}}
		defer tr.CloseIdleConnections()
		req, _ := http.NewRequestWithContext(ctx, "GET", origin.URL, nil)
		res, e := (&http.Client{Transport: tr}).Do(req)
		if e != nil {
			return nil, e
		}
		defer res.Body.Close()
		return io.ReadAll(res.Body)
	}
	if _, err := fetch(); err == nil {
		t.Fatal("guard allowed a direct connection")
	}
	if hits.Load() != 0 {
		t.Fatal("guard leaked traffic")
	}
	if err := replace(v, candidate); err != nil {
		t.Fatal(err)
	}
	got, err := fetch()
	if err != nil {
		t.Fatal(err)
	}
	if string(got) != body {
		t.Fatalf("encrypted payload mismatch: %d bytes", len(got))
	}
	streamCtx, streamCancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer streamCancel()
	streamTransport := &http.Transport{DisableKeepAlives: true, DialContext: func(ctx context.Context, network, address string) (net.Conn, error) {
		d, e := xnet.ParseDestination("tcp:" + address)
		if e != nil {
			return nil, e
		}
		return core.Dial(ctx, v, d)
	}}
	defer streamTransport.CloseIdleConnections()
	streamRequest, _ := http.NewRequestWithContext(streamCtx, "GET", origin.URL+"/stream", nil)
	streamResponse, err := (&http.Client{Transport: streamTransport}).Do(streamRequest)
	if err != nil {
		t.Fatal(err)
	}
	defer streamResponse.Body.Close()
	if _, err := io.ReadFull(streamResponse.Body, make([]byte, 5)); err != nil {
		t.Fatal(err)
	}
	guard(v)
	ended := make(chan error, 1)
	go func() { _, err := streamResponse.Body.Read(make([]byte, 1)); ended <- err }()
	select {
	case err := <-ended:
		if err == nil {
			t.Fatal("old encrypted stream remained live")
		}
	case <-time.After(time.Second):
		t.Fatal("old stream was not stopped on outbound switch")
	}
	before := hits.Load()
	if _, err := fetch(); err == nil {
		t.Fatal("removed proxy fell through to direct")
	}
	if hits.Load() != before {
		t.Fatal("outbound switch leaked cleartext")
	}
	if err := replace(v, candidate); err != nil {
		t.Fatal(err)
	}
	if _, err := fetch(); err != nil {
		t.Fatal("failed to recover", err)
	}
}
func TestProfileRejectsUnsafeTLSAndWrongProtocol(t *testing.T) {
	c := testcandidate(t, 443, "unused")
	c.Outbound["streamSettings"].(map[string]any)["tlsSettings"].(map[string]any)["allowInsecure"] = true
	if validate(c) == nil {
		t.Fatal("accepted insecure TLS")
	}
	c = testcandidate(t, 443, "unused")
	c.Outbound["protocol"] = "freedom"
	if validate(c) == nil {
		t.Fatal("accepted unencrypted outbound")
	}
}
func TestDNSRulesPrecedeSplitRulesAndDefaultBlocks(t *testing.T) {
	b, err := config(request{DirectDomains: []string{"domain:example.org"}, DirectIPs: []string{"0.0.0.0/0"}}, false)
	if err != nil {
		t.Fatal(err)
	}
	var doc map[string]any
	json.Unmarshal(b, &doc)
	out := doc["outbounds"].([]any)
	if out[0].(map[string]any)["protocol"] != "blackhole" {
		t.Fatal("unsafe default")
	}
	rules := doc["routing"].(map[string]any)["rules"].([]any)
	if rules[1].(map[string]any)["port"] != "53" || rules[1].(map[string]any)["outboundTag"] != "proxy" {
		t.Fatal("DNS can use direct split")
	}
}
func TestInvalidCommandDoesNotExposeProfile(t *testing.T) {
	reply := Handle("start", `{"outbound":{"password":"never-print-this"}}`)
	if strings.Contains(reply, "never-print-this") || !strings.Contains(reply, strconv.Quote("ok")+":false") {
		t.Fatal("unsafe error", reply)
	}
}
