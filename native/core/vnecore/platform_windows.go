package vnecore

import (
	"golang.zx2c4.com/wireguard/windows/tunnel/firewall"
	"golang.zx2c4.com/wireguard/windows/tunnel/winipcfg"
	"net"
)

func prepareTunFD(int) error { return nil }
func tunSettings() map[string]any {
	return map[string]any{"name": "VNE", "desc": "VNE VPN", "mtu": 1280, "gateway": []string{"172.29.0.1/30", "fd39:766e::1/126"}, "dns": []string{"1.1.1.1", "1.0.0.1"}, "autoSystemRoutingTable": []string{"0.0.0.0/1", "128.0.0.0/1", "::/1", "8000::/1"}, "autoSystemWfpBlockLeak": []string{"dns", "misconfigtun"}}
}
func enableKillSwitch() error {
	iface, err := net.InterfaceByName("VNE")
	if err != nil {
		return err
	}
	luid, err := winipcfg.LUIDFromIndex(uint32(iface.Index))
	if err != nil {
		return err
	}
	return firewall.EnableFirewall(uint64(luid), false, nil)
}
func disableKillSwitch() error       { return firewall.DisableFirewall() }
func savedKillSwitch() (bool, error) { return firewall.FirewallActive() }
