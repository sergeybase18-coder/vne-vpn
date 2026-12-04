// SPDX-License-Identifier: MIT
// VNE additions to the pinned WireGuard Windows firewall helper.
package firewall

import (
	"crypto/md5"
	"encoding/binary"
	"fmt"
	"syscall"
	"unsafe"

	"golang.org/x/sys/windows"
)

// Stable private keys allow a new service process to atomically replace or
// remove its old policy. Never change this namespace without a migration.
var vneProvider = windows.GUID{Data1: 0x6676728d, Data2: 0xc93e, Data3: 0x4f39, Data4: [8]byte{0x9d, 0x87, 0x8c, 0x76, 0x6e, 0x19, 0x80, 0x40}}
var vneSublayer = windows.GUID{Data1: 0x6676728d, Data2: 0xc93e, Data3: 0x4f39, Data4: [8]byte{0x9d, 0x87, 0x8c, 0x76, 0x6e, 0x19, 0x80, 0x41}}

const vneMaxFilters = 256

var vneNextFilter int
var vneWfp = windows.NewLazySystemDLL("fwpuclnt.dll")

func vneFilterKey(index int) windows.GUID {
	h := md5.Sum([]byte(fmt.Sprintf("VNE-VPN-persistent-WFP-v1/%d", index)))
	var tail [8]byte
	copy(tail[:], h[8:])
	return windows.GUID{Data1: binary.LittleEndian.Uint32(h[:4]), Data2: binary.LittleEndian.Uint16(h[4:6]), Data3: binary.LittleEndian.Uint16(h[6:8]), Data4: tail}
}

func vneCall(name string, args ...uintptr) error {
	result, _, _ := vneWfp.NewProc(name).Call(args...)
	if code := uint32(result); code != 0 {
		return syscall.Errno(code)
	}
	return nil
}

func vneDelete(session uintptr, name string, key windows.GUID, missing syscall.Errno) error {
	err := vneCall(name, session, uintptr(unsafe.Pointer(&key)))
	if err == missing {
		return nil
	}
	return err
}

// All deletion and installation calls run inside one WFP transaction. A crash
// or an error rolls back to the previous complete blocking policy.
func vneClearObjects(session uintptr) error {
	for i := 0; i < vneMaxFilters; i++ {
		if err := vneDelete(session, "FwpmFilterDeleteByKey0", vneFilterKey(i), 0x80320003); err != nil {
			return err
		}
	}
	if err := vneDelete(session, "FwpmSubLayerDeleteByKey0", vneSublayer, 0x80320007); err != nil {
		return err
	}
	return vneDelete(session, "FwpmProviderDeleteByKey0", vneProvider, 0x80320005)
}

// Existing upstream rule construction, priorities, SID/path exemptions and
// IPv4/IPv6 rules stay intact. Only object identity and lifetime are changed.
func fwpmFilterAdd0(session uintptr, filter *wtFwpmFilter0, sd uintptr, id *uint64) error {
	if vneNextFilter >= vneMaxFilters {
		return fmt.Errorf("VNE firewall rule limit exceeded")
	}
	filter.filterKey = vneFilterKey(vneNextFilter)
	vneNextFilter++
	filter.flags |= cFWPM_FILTER_FLAG_PERSISTENT
	return fwpmFilterAdd0Native(session, filter, sd, id)
}

// FirewallActive also works in a fresh process, after the owning service died.
func FirewallActive() (bool, error) {
	session, err := createWfpSession()
	if err != nil {
		return false, err
	}
	defer fwpmEngineClose0(session)
	key := vneFilterKey(0)
	var filter *wtFwpmFilter0
	err = vneCall("FwpmFilterGetByKey0", session, uintptr(unsafe.Pointer(&key)), uintptr(unsafe.Pointer(&filter)))
	if err == syscall.Errno(0x80320003) {
		return false, nil
	}
	if err != nil {
		return false, err
	}
	fwpmFreeMemory0(unsafe.Pointer(&filter))
	return true, nil
}
