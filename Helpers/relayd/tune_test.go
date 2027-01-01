package main

import (
	"bytes"
	"net"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func cappedGate(t *testing.T, limit *atomic.Int32) *net.UDPAddr {
	t.Helper()
	c, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { c.Close() })
	var mu sync.Mutex
	seen := map[string]int{}
	go func() {
		buf := make([]byte, 65535)
		for {
			n, a, err := c.ReadFromUDP(buf)
			if err != nil {
				return
			}
			mu.Lock()
			seen[a.String()]++
			over := seen[a.String()] > int(limit.Load())
			mu.Unlock()
			if over {
				continue
			}
			out := append([]byte(nil), buf[:n]...)
			if bytes.HasPrefix(out, probeMagic) {
				out = append(append([]byte(nil), pongMagic...), out[len(probeMagic):]...)
			}
			_, _ = c.WriteToUDP(out, a)
		}
	}()
	return c.LocalAddr().(*net.UDPAddr)
}

func TestMeasureCut(t *testing.T) {
	for _, limit := range []int32{1, 6, 28, 1000} {
		l := new(atomic.Int32)
		l.Store(limit)
		want := min(int(limit), tuneBurst)
		if got := measureCut(cappedGate(t, l), tuneBurst, time.Millisecond, 200*time.Millisecond); got != want {
			t.Errorf("limit %d: measured %d, want %d", limit, got, want)
		}
	}
}

func TestRotateFor(t *testing.T) {
	for _, c := range []struct{ cut, want int }{{1, 1}, {2, 1}, {6, 5}, {20, 19}, {28, 22}, {32, 22}} {
		if got := rotateFor(c.cut, 32, 22); got != c.want {
			t.Errorf("cut %d: %d, want %d", c.cut, got, c.want)
		}
	}
}

func TestRelayAdaptsToTighterCap(t *testing.T) {
	l := new(atomic.Int32)
	l.Store(6)
	gate := cappedGate(t, l)
	r, err := newRelay("127.0.0.1", gate.Port, "127.0.0.1:0", 22, 8*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	go r.uplink()
	go r.tuneLoop()
	deadline := time.Now().Add(4 * time.Second)
	for r.rotate.Load() != 5 && time.Now().Before(deadline) {
		time.Sleep(20 * time.Millisecond)
	}
	if got := r.rotate.Load(); got != 5 {
		t.Fatalf("rotate is %d, want 5", got)
	}
	r.mu.Lock()
	r.cnt = 1000
	r.mu.Unlock()
	if got := sendAndCount(t, r.local.LocalAddr().(*net.UDPAddr), 200); got != 200 {
		t.Fatalf("got %d/200 echoes", got)
	}
}
