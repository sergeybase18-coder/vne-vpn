package vnecore

import (
	"os"
	"testing"
)

// Run elevated beside the bundled wintun.dll on a disposable Windows runner.
// Only an empty blocking configuration is used, so errors cannot contain keys.
func TestWindowsKernelStartup(t *testing.T) {
	if os.Getenv("VNE_WINDOWS_KERNEL_TEST") != "1" {
		t.Skip("requires an elevated disposable Windows machine")
	}
	v, err := newInstance(request{}, true)
	if err != nil {
		t.Fatal("blocking TUN startup:", err)
	}
	defer v.Close()
	// WFP's identity-bound exemption requires an SCM service token. The
	// installed-service smoke test exercises it; a standalone test does not.
}
