package vnecore

import "testing"

func TestTraceCountry(t *testing.T) {
	body := []byte("fl=1\nh=1.1.1.1\nip=203.0.113.7\nts=1\nloc=RU\ntls=TLSv1.3\n")
	if got := traceCountry(body); got != "ru" {
		t.Fatalf("traceCountry = %q", got)
	}
	if got := traceCountry([]byte("ip=1.2.3.4\n")); got != "" {
		t.Fatalf("no loc must give empty, got %q", got)
	}
}

func TestExitMatches(t *testing.T) {
	c := candidate{Country: "de"}
	if !exitMatches(c, "de") || exitMatches(c, "nl") || exitMatches(c, "") {
		t.Fatal("exit country must match the selected country exactly")
	}
}

func TestSuspectStall(t *testing.T) {
	cases := []struct {
		up, down int64
		want     bool
	}{
		{64 << 10, 0, true},          // sending, nothing comes back
		{64 << 10, 2 << 20, false},   // normal download
		{8 << 10, 0, false},          // idle keep-alives
		{256 << 10, 20 << 10, false}, // upload with acks
		{256 << 10, 10 << 10, true},  // upload, almost no reply
	}
	for _, c := range cases {
		if got := suspectStall(c.up, c.down); got != c.want {
			t.Errorf("suspectStall(%d,%d)=%v want %v", c.up, c.down, got, c.want)
		}
	}
}

func TestLooksThrottled(t *testing.T) {
	cases := []struct {
		up, down int64
		want     bool
	}{
		{200 << 10, 0, true},          // requests go out, nothing comes back
		{200 << 10, 300 << 10, false}, // normal browsing
		{8 << 20, 4 << 10, false},     // bulk upload: little download is normal
		{10 << 10, 0, false},          // idle
	}
	for _, c := range cases {
		if got := looksThrottled(c.up, c.down); got != c.want {
			t.Errorf("looksThrottled(%d,%d)=%v want %v", c.up, c.down, got, c.want)
		}
	}
}
