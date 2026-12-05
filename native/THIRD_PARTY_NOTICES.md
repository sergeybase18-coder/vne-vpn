# VNE native components

VNE uses upstream components with one reviewed MPL-2.0 Xray fix. Versions are locked in `core/go.mod` and
`core/go.sum`; the Xray revision is `b26a91de4f3294e26a0ad0a970b81a386a41f789`
(v26.9.30). `core/prepare_upstream.py` moves the Hysteria session-manager closed-state read under its existing RWMutex; the rest of Xray is unchanged. No code from Claude, Amnezia Client or sing-box is used.

| Component | Source | License |
| --- | --- | --- |
| Xray-core | https://github.com/XTLS/Xray-core | MPL-2.0 |
| gVisor | https://github.com/google/gvisor | Apache-2.0 |
| WireGuard for Windows firewall and IP configuration library | https://git.zx2c4.com/wireguard-windows | MIT |
| Wintun 0.14.1 binary | https://www.wintun.net/ | Wintun binary redistribution license (bundled with Windows installer) |
| go-winio 0.6.2 | https://github.com/microsoft/go-winio | MIT |
| Go and gomobile | https://go.dev/ | BSD-3-Clause |
| Flutter | https://github.com/flutter/flutter | BSD-3-Clause |
| Microsoft Visual C++ runtime (application-local Windows deployment) | https://learn.microsoft.com/en-us/cpp/windows/redistributing-visual-cpp-files | Microsoft Visual Studio redistributable-code terms |

Android uses VpnService directly. Windows uses a separate LocalSystem service;
its named pipe allows only SYSTEM and elevated local administrators. Included
WireGuard code is a firewall helper, not an implemented AmneziaWG protocol.
The MIT helper is patched reproducibly by `core/prepare_firewall.py` with
`core/patches/firewall_vne_windows.go.inc`: VNE-owned persistent WFP objects,
transactional policy replacement/removal, and recovery after service death.
Original rule priorities and service SID/path exemptions are retained.
NaiveProxy and AmneziaWG profiles are rejected explicitly by this build.
