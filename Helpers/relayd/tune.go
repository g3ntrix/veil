package main

import (
	"bytes"
	"encoding/binary"
	"net"
	"sync"
	"time"
)

const (
	safeRotate   = 5
	tuneBurst    = 32
	tuneEvery    = 30 * time.Second
	tuneMinGap   = 5 * time.Second
	tuneSpacing  = 5 * time.Millisecond
	tuneWait     = 1200 * time.Millisecond
	stallUpPkts  = 30
	stallTimeout = 3 * time.Second
)

func measureCut(srv *net.UDPAddr, count int, spacing, wait time.Duration) int {
	var wg sync.WaitGroup
	best := [2]int{}
	for i := range best {
		wg.Add(1)
		go func() {
			defer wg.Done()
			best[i] = burst(srv, count, spacing, wait)
		}()
	}
	wg.Wait()
	return max(best[0], best[1])
}

func burst(srv *net.UDPAddr, count int, spacing, wait time.Duration) int {
	c, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4zero})
	if err != nil {
		return 0
	}
	defer c.Close()
	go func() {
		pkt := make([]byte, len(probeMagic)+8)
		copy(pkt, probeMagic)
		for i := 0; i < count; i++ {
			binary.BigEndian.PutUint64(pkt[len(probeMagic):], uint64(i))
			_, _ = c.WriteToUDP(pkt, srv)
			time.Sleep(spacing)
		}
	}()
	_ = c.SetReadDeadline(time.Now().Add(time.Duration(count)*spacing + wait))
	reached := 0
	buf := make([]byte, 2048)
	for reached < count {
		n, _, err := c.ReadFromUDP(buf)
		if err != nil {
			break
		}
		if n < len(pongMagic)+8 || !bytes.HasPrefix(buf[:n], pongMagic) {
			continue
		}
		if seq := binary.BigEndian.Uint64(buf[len(pongMagic):]); seq < uint64(count) {
			reached = max(reached, int(seq)+1)
		}
	}
	return reached
}

func rotateFor(cut, count, most int) int {
	if cut >= count {
		return most
	}
	return min(most, max(1, cut-1))
}

func (r *udpRelay) tuneLoop() {
	raise := 0
	for {
		if cut := measureCut(r.server, tuneBurst, tuneSpacing, tuneWait); cut > 0 {
			next, now := rotateFor(cut, tuneBurst, r.maxRotate), int(r.rotate.Load())
			switch {
			case next <= now:
				raise = 0
				r.rotate.Store(int32(next))
			case raise > 0:
				r.rotate.Store(int32(min(raise, next)))
				raise = next
			default:
				raise = next
			}
		}
		r.waitForTune()
	}
}

func (r *udpRelay) waitForTune() {
	start, lastDown := time.Now(), r.downPkts.Load()
	upMark, quietSince := r.upPkts.Load(), time.Now()
	for time.Since(start) < tuneEvery {
		time.Sleep(500 * time.Millisecond)
		if d := r.downPkts.Load(); d != lastDown {
			lastDown, upMark, quietSince = d, r.upPkts.Load(), time.Now()
			continue
		}
		stalled := r.upPkts.Load()-upMark > stallUpPkts && time.Since(quietSince) > stallTimeout
		if stalled && time.Since(start) > tuneMinGap {
			return
		}
	}
}
