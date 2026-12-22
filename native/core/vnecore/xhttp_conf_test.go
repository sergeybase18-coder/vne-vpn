package vnecore

import (
	"bytes"
	"testing"

	"github.com/xtls/xray-core/infra/conf/serial"
)

// D-028: клиент добавляет xmux в xhttpSettings и regexp/domain-правила direct.
func TestXhttpXmuxAndRuRulesParse(t *testing.T) {
	j := `{"outbounds":[{"tag":"proxy","protocol":"vless","settings":{"vnext":[{"address":"192.0.2.1","port":2083,"users":[{"id":"00000000-0000-0000-0000-000000000001","encryption":"none"}]}]},
"streamSettings":{"network":"xhttp","security":"reality","realitySettings":{"serverName":"example.com","publicKey":"Z84J2IelR9ch3k8VtlVhhs5ycBUlXA7wHBWcBrjqnAw","shortId":"0123456789abcdef","fingerprint":"chrome"},
"xhttpSettings":{"path":"/vne","mode":"auto","xmux":{"maxConnections":1}}}},{"tag":"direct","protocol":"freedom"}],
"routing":{"rules":[{"type":"field","domain":["regexp:\\.ru$","regexp:\\.xn--p1ai$","domain:yandex.net"],"outboundTag":"direct"}]}}`
	if _, err := serial.LoadJSONConfig(bytes.NewReader([]byte(j))); err != nil {
		t.Fatal(err)
	}
}
