package vnecore

import (
	"errors"
	"os"
	"strconv"
)

func prepareTunFD(fd int) error {
	if fd <= 0 {
		return errors.New("invalid TUN fd")
	}
	return os.Setenv("XRAY_TUN_FD", strconv.Itoa(fd))
}
func tunSettings() map[string]any    { return map[string]any{"name": "VNE", "mtu": 1280} }
func enableKillSwitch() error        { return nil } // VpnService retains the descriptor.
func disableKillSwitch() error       { return nil }
func savedKillSwitch() (bool, error) { return false, nil }
