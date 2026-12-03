//go:build !android && !windows

package vnecore

import "errors"

func prepareTunFD(int) error      { return errors.New("unsupported platform") }
func tunSettings() map[string]any { return map[string]any{"name": "VNE", "mtu": 1280} }
func enableKillSwitch() error     { return errors.New("unsupported platform") }
func disableKillSwitch()          {}
