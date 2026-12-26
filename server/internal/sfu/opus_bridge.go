package sfu

import (
	"encoding/binary"
	"fmt"
	"sync"
	"time"

	"github.com/darui3018823/opus"
)

const (
	// OpusSampleRate is the WebRTC standard 48 kHz Opus clock rate.
	OpusSampleRate = 48000
	// OpusChannels is stereo (2 channels) for rich game/music audio.
	OpusChannels = 2
	// OpusFrameSamples is 20ms per channel at 48 kHz (960 samples/ch).
	OpusFrameSamples = 960
	// OpusFramePCMInts is 960 * 2 interleaved int16 samples (3840 bytes).
	OpusFramePCMInts = OpusFrameSamples * OpusChannels
	// OpusFrameDuration is 20ms per encoded packet.
	OpusFrameDuration = 20 * time.Millisecond
)

// PCMOpusEncoder accumulates arbitrary-sized 48kHz stereo signed 16-bit LE PCM chunks
// and encodes complete 20ms frames into raw RFC 6716 Opus packets without CGO.
type PCMOpusEncoder struct {
	mu  sync.Mutex
	enc *opus.Encoder
	buf []int16
}

// NewPCMOpusEncoder creates a music-tuned pure-Go 48kHz stereo Opus encoder (128 kbps VBR).
func NewPCMOpusEncoder() (*PCMOpusEncoder, error) {
	enc, err := opus.NewEncoder(OpusSampleRate, OpusChannels, opus.ApplicationAudio)
	if err != nil {
		return nil, fmt.Errorf("create opus encoder: %w", err)
	}
	if err := enc.SetBitrate(128000); err != nil {
		return nil, fmt.Errorf("set opus bitrate: %w", err)
	}
	if err := enc.SetComplexity(5); err != nil {
		return nil, fmt.Errorf("set opus complexity: %w", err)
	}
	enc.SetVBR(true)
	enc.SetSignalType(opus.SignalMusic)

	return &PCMOpusEncoder{
		enc: enc,
		buf: make([]int16, 0, OpusFramePCMInts*4),
	}, nil
}

// FeedPCM16LE appends interleaved 48kHz stereo PCM16 LE bytes and returns zero or more
// newly encoded 20ms raw Opus packets.
func (e *PCMOpusEncoder) FeedPCM16LE(raw []byte) ([][]byte, error) {
	sampleCount := len(raw) / 2
	if sampleCount <= 0 {
		return nil, nil
	}

	e.mu.Lock()
	defer e.mu.Unlock()

	for i := 0; i < sampleCount; i++ {
		s := int16(binary.LittleEndian.Uint16(raw[i*2 : i*2+2]))
		e.buf = append(e.buf, s)
	}

	// Hard cap buffered audio to 200ms (10 frames) to avoid latency buildup under stalls.
	const maxBuffered = OpusFramePCMInts * 10
	if len(e.buf) > maxBuffered {
		drop := len(e.buf) - maxBuffered
		e.buf = append(e.buf[:0], e.buf[drop:]...)
	}

	var packets [][]byte
	for len(e.buf) >= OpusFramePCMInts {
		pkt, err := e.enc.Encode(e.buf[:OpusFramePCMInts], OpusFrameSamples)
		if err != nil {
			// Discard failed frame so subsequent frames recover cleanly.
			remaining := len(e.buf) - OpusFramePCMInts
			copy(e.buf, e.buf[OpusFramePCMInts:])
			e.buf = e.buf[:remaining]
			return packets, fmt.Errorf("opus encode: %w", err)
		}
		packets = append(packets, pkt)

		remaining := len(e.buf) - OpusFramePCMInts
		copy(e.buf, e.buf[OpusFramePCMInts:])
		e.buf = e.buf[:remaining]
	}
	return packets, nil
}
