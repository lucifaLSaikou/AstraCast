package sfu

import (
	"encoding/binary"
	"math"
	"testing"
	"time"
)

func makeStereoSinePCM16(frames int, freqHz float64) []byte {
	out := make([]byte, frames*2*2)
	for i := 0; i < frames; i++ {
		v := math.Sin(2 * math.Pi * freqHz * float64(i) / float64(OpusSampleRate))
		s := int16(v * 16000)
		binary.LittleEndian.PutUint16(out[i*4:i*4+2], uint16(s))
		binary.LittleEndian.PutUint16(out[i*4+2:i*4+4], uint16(s))
	}
	return out
}

func TestPCMOpusEncoderSplitAndFullFrames(t *testing.T) {
	enc, err := NewPCMOpusEncoder()
	if err != nil {
		t.Fatalf("NewPCMOpusEncoder: %v", err)
	}

	// Feed half a 20ms frame first -> expect 0 packets
	half := makeStereoSinePCM16(480, 440.0)
	pkts, err := enc.FeedPCM16LE(half)
	if err != nil {
		t.Fatalf("Feed half frame: %v", err)
	}
	if len(pkts) != 0 {
		t.Fatalf("expected 0 packets for half frame, got %d", len(pkts))
	}

	// Feed remaining half + 1 full frame -> expect 2 Opus packets
	rest := makeStereoSinePCM16(480+960, 440.0)
	t0 := time.Now()
	pkts, err = enc.FeedPCM16LE(rest)
	elapsed := time.Since(t0)
	if err != nil {
		t.Fatalf("Feed rest frames: %v", err)
	}
	if len(pkts) != 2 {
		t.Fatalf("expected 2 Opus packets, got %d", len(pkts))
	}
	for idx, pkt := range pkts {
		if len(pkt) < 2 {
			t.Fatalf("packet %d too short: %d bytes", idx, len(pkt))
		}
	}
	t.Logf("encoded 2x20ms stereo Opus packets (%dB, %dB) in %v", len(pkts[0]), len(pkts[1]), elapsed)
}
