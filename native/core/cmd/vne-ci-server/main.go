// A loopback-only REALITY fixture for the Android runtime acceptance test.
// It is never packaged with either client. Private keys exist only in memory.
package main

import (
	"bytes"
	"crypto/ecdh"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"flag"
	"fmt"
	"net/url"
	"os"
	"os/signal"
	"syscall"

	_ "github.com/sergeybase18-coder/vne-vpn/native/core/vnecore"
	"github.com/xtls/xray-core/core"
	"github.com/xtls/xray-core/infra/conf/serial"
	_ "github.com/xtls/xray-core/proxy/vless/inbound"
)

func main() {
	output := flag.String("out", "live-profile.uri", "public fixture URI output")
	flag.Parse()
	key, err := ecdh.X25519().GenerateKey(rand.Reader)
	if err != nil {
		panic("unable to create test key")
	}
	const uuid = "ed6ea550-6fc9-4c48-bf42-df0087598701"
	const sni = "www.cloudflare.com"
	const shortID = "0123456789abcdef"
	cfg := map[string]any{
		"log": map[string]any{"loglevel": "none", "access": "none", "error": "none"},
		"inbounds": []any{map[string]any{
			"listen": "127.0.0.1", "port": 24443, "protocol": "vless",
			"settings": map[string]any{"decryption": "none", "clients": []any{map[string]any{"id": uuid, "flow": "xtls-rprx-vision"}}},
			"streamSettings": map[string]any{"network": "tcp", "security": "reality", "realitySettings": map[string]any{
				"target": sni + ":443", "serverNames": []string{sni}, "privateKey": base64.RawURLEncoding.EncodeToString(key.Bytes()), "shortIds": []string{shortID},
			}},
		}},
		"outbounds": []any{map[string]any{"protocol": "freedom"}},
	}
	raw, _ := json.Marshal(cfg)
	pb, err := serial.LoadJSONConfig(bytes.NewReader(raw))
	if err != nil {
		panic("invalid private fixture configuration")
	}
	server, err := core.New(pb)
	if err != nil {
		panic("unable to create private fixture")
	}
	defer server.Close()
	if server.Start() != nil {
		panic("unable to start loopback fixture")
	}
	q := url.Values{"security": {"reality"}, "type": {"tcp"}, "flow": {"xtls-rprx-vision"}, "sni": {sni}, "fp": {"chrome"}, "sid": {shortID}, "pbk": {base64.RawURLEncoding.EncodeToString(key.PublicKey().Bytes())}}
	// 10.0.2.2 maps to the host loopback inside the Android emulator.
	uri := "vless://" + uuid + "@10.0.2.2:24443?" + q.Encode()
	if os.WriteFile(*output, []byte(uri), 0600) != nil {
		panic("unable to write public fixture URI")
	}
	fmt.Println("Private loopback REALITY fixture ready")
	done := make(chan os.Signal, 1)
	signal.Notify(done, os.Interrupt, syscall.SIGTERM)
	<-done
}
