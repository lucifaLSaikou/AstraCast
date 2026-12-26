package sfu

import (
	"errors"
	"io"
	"log"
	"strings"
	"sync"
	"time"

	"github.com/pion/rtp"
	"github.com/pion/webrtc/v4"
	"github.com/pion/webrtc/v4/pkg/media"

	"astracast-core/internal/ingest"
)

const (
	MaxSyncDelayMs       = 12000
	maxDelayWindow       = 13 * time.Second
	maxDelayBufferBytes  = 48 * 1024 * 1024 // 48 MB hard cap per stream (supports 1080p60 @ 15Mbps x 12s)
	syncPacerTick        = 5 * time.Millisecond
	fastForwardThreshold = 320 * time.Millisecond
)

type timedRTP struct {
	arrivedAt  time.Time
	raw        []byte
	origTs     uint32
	isKeyframe bool
}

// delayedRTPPacer maintains a bounded compressed RTP ring buffer and emits packets onto a
// synchronized TrackLocalStaticRTP at `arrivedAt + targetDelay`, preserving monotonic RTP
// sequence numbers and timestamps across dynamic delay changes.
type delayedRTPPacer struct {
	streamID     string
	mimeType     string
	isVideo      bool
	clockRate    uint32
	track        *webrtc.TrackLocalStaticRTP
	onRequestIDR func()

	mu           sync.Mutex
	closed       bool
	targetDelay  time.Duration
	buf          []timedRTP
	totalBytes   int
	outSeqInit   bool
	outSeq       uint16
	tsOffsetInit bool
	tsOffset     int64
	lastOutTs    uint32
	lastOutWall  time.Time
	needKeyframe bool
	notifyCh     chan struct{}
	stopCh       chan struct{}
}

func newDelayedRTPPacer(
	streamID string,
	mimeType string,
	isVideo bool,
	clockRate uint32,
	track *webrtc.TrackLocalStaticRTP,
	onRequestIDR func(),
	initialDelay time.Duration,
) *delayedRTPPacer {
	if clockRate == 0 {
		if isVideo {
			clockRate = 90000
		} else {
			clockRate = 48000
		}
	}
	p := &delayedRTPPacer{
		streamID:     streamID,
		mimeType:     strings.ToLower(mimeType),
		isVideo:      isVideo,
		clockRate:    clockRate,
		track:        track,
		onRequestIDR: onRequestIDR,
		targetDelay:  clampDelay(initialDelay),
		notifyCh:     make(chan struct{}, 1),
		stopCh:       make(chan struct{}),
	}
	go p.run()
	return p
}

func clampDelay(d time.Duration) time.Duration {
	if d < 0 {
		return 0
	}
	maxD := time.Duration(MaxSyncDelayMs) * time.Millisecond
	if d > maxD {
		return maxD
	}
	return d
}

func (p *delayedRTPPacer) SetDelay(d time.Duration) {
	clamped := clampDelay(d)
	p.mu.Lock()
	prev := p.targetDelay
	p.targetDelay = clamped
	if clamped != prev {
		// Re-anchor RTP timestamps smoothly upon resuming after a pause or jump so
		// client WebRTC jitter buffers (especially flutter_webrtc) never freeze!
		p.tsOffsetInit = false
	}
	if clamped < prev && prev-clamped >= fastForwardThreshold && p.isVideo {
		p.needKeyframe = true
	}
	p.mu.Unlock()
	p.signal()
}

func (p *delayedRTPPacer) Push(raw []byte) {
	if len(raw) < 12 {
		return
	}
	var pkt rtp.Packet
	if err := pkt.Unmarshal(raw); err != nil {
		return
	}
	cp := make([]byte, len(raw))
	copy(cp, raw)

	isKF := !p.isVideo || isVideoRTPKeyframe(p.mimeType, pkt.Payload)
	now := time.Now()

	p.mu.Lock()
	if p.closed {
		p.mu.Unlock()
		return
	}
	p.buf = append(p.buf, timedRTP{
		arrivedAt:  now,
		raw:        cp,
		origTs:     pkt.Timestamp,
		isKeyframe: isKF,
	})
	p.totalBytes += len(cp)

	// Enforce hard time & memory bounds so buffer never leaks RAM.
	expireBefore := now.Add(-maxDelayWindow)
	dropCount := 0
	for dropCount < len(p.buf) && (p.totalBytes > maxDelayBufferBytes || p.buf[dropCount].arrivedAt.Before(expireBefore)) {
		p.totalBytes -= len(p.buf[dropCount].raw)
		dropCount++
	}
	if dropCount > 0 {
		p.buf = append([]timedRTP(nil), p.buf[dropCount:]...)
	}
	immediate := p.targetDelay == 0
	p.mu.Unlock()

	if immediate {
		p.signal()
	}
}

func (p *delayedRTPPacer) signal() {
	select {
	case p.notifyCh <- struct{}{}:
	default:
	}
}

func (p *delayedRTPPacer) Close() {
	p.mu.Lock()
	if p.closed {
		p.mu.Unlock()
		return
	}
	p.closed = true
	p.buf = nil
	p.totalBytes = 0
	close(p.stopCh)
	p.mu.Unlock()
}

func (p *delayedRTPPacer) run() {
	ticker := time.NewTicker(syncPacerTick)
	defer ticker.Stop()

	for {
		select {
		case <-p.stopCh:
			return
		case <-p.notifyCh:
			p.flushDue()
		case <-ticker.C:
			p.flushDue()
		}
	}
}

func (p *delayedRTPPacer) flushDue() {
	var toEmit []timedRTP
	var requestIDR bool

	now := time.Now()
	p.mu.Lock()
	if p.closed || len(p.buf) == 0 {
		p.mu.Unlock()
		return
	}
	cutoff := now.Add(-p.targetDelay)

	// If delay was reduced and head is lagging significantly behind cutoff, jump forward cleanly.
	if p.buf[0].arrivedAt.Before(cutoff.Add(-fastForwardThreshold)) {
		if !p.isVideo {
			// Audio: every Opus packet is independent; drop stale packets up to cutoff - 40ms.
			keepFrom := 0
			audioFloor := cutoff.Add(-40 * time.Millisecond)
			for keepFrom < len(p.buf) && p.buf[keepFrom].arrivedAt.Before(audioFloor) {
				p.totalBytes -= len(p.buf[keepFrom].raw)
				keepFrom++
			}
			if keepFrom > 0 {
				p.buf = append([]timedRTP(nil), p.buf[keepFrom:]...)
				p.tsOffsetInit = false
			}
		} else {
			// Video: find latest keyframe at or before cutoff so decoder never corrupts!
			kfIdx := -1
			for i := len(p.buf) - 1; i >= 0; i-- {
				if p.buf[i].arrivedAt.After(cutoff) {
					continue
				}
				if p.buf[i].isKeyframe {
					kfIdx = i
					break
				}
			}
			if kfIdx > 0 {
				for i := 0; i < kfIdx; i++ {
					p.totalBytes -= len(p.buf[i].raw)
				}
				p.buf = append([]timedRTP(nil), p.buf[kfIdx:]...)
				p.tsOffsetInit = false
				p.needKeyframe = false
			} else if p.needKeyframe {
				p.needKeyframe = false
				requestIDR = true
			}
		}
	}

	// Collect all packets due at or before cutoff (bounded batch per tick to keep pacing smooth).
	emitCount := 0
	const maxBatch = 48
	for emitCount < len(p.buf) && emitCount < maxBatch && !p.buf[emitCount].arrivedAt.After(cutoff) {
		p.totalBytes -= len(p.buf[emitCount].raw)
		emitCount++
	}
	if emitCount > 0 {
		toEmit = make([]timedRTP, emitCount)
		copy(toEmit, p.buf[:emitCount])
		remaining := len(p.buf) - emitCount
		if remaining == 0 {
			p.buf = p.buf[:0]
		} else {
			copy(p.buf, p.buf[emitCount:])
			p.buf = p.buf[:remaining]
		}
	}
	p.mu.Unlock()

	if requestIDR && p.onRequestIDR != nil {
		p.onRequestIDR()
	}

	for _, item := range toEmit {
		p.emitPacket(item)
	}
}

func (p *delayedRTPPacer) emitPacket(item timedRTP) {
	var pkt rtp.Packet
	if err := pkt.Unmarshal(item.raw); err != nil {
		return
	}

	p.mu.Lock()
	if !p.outSeqInit {
		p.outSeqInit = true
		p.outSeq = pkt.SequenceNumber
	} else {
		p.outSeq++
	}
	pkt.SequenceNumber = p.outSeq

	now := time.Now()
	if !p.tsOffsetInit {
		if !p.lastOutWall.IsZero() {
			elapsed := now.Sub(p.lastOutWall)
			if elapsed < time.Millisecond {
				elapsed = time.Millisecond
			}
			expectedTs := p.lastOutTs + uint32(elapsed.Seconds()*float64(p.clockRate))
			p.tsOffset = int64(expectedTs) - int64(item.origTs)
		} else {
			p.tsOffset = 0
		}
		p.tsOffsetInit = true
	}
	adjTs := uint32(int64(item.origTs) + p.tsOffset)
	pkt.Timestamp = adjTs
	p.lastOutTs = adjTs
	p.lastOutWall = now
	p.mu.Unlock()

	if err := p.track.WriteRTP(&pkt); err != nil && !errors.Is(err, io.ErrClosedPipe) {
		log.Printf("[sfu-sync] stream %s write delayed rtp err: %v", p.streamID, err)
	}
}

// isVideoRTPKeyframe inspects raw H.264 / VP8 / VP9 RTP payloads to detect sync-safe keyframes.
func isVideoRTPKeyframe(mime string, payload []byte) bool {
	if len(payload) < 2 {
		return false
	}
	switch {
	case strings.Contains(mime, "h264"):
		nalType := payload[0] & 0x1F
		if nalType == 5 || nalType == 7 {
			return true
		}
		if nalType == 28 { // FU-A fragmentation unit
			startBit := (payload[1] & 0x80) != 0
			innerType := payload[1] & 0x1F
			return startBit && (innerType == 5 || innerType == 7)
		}
		if nalType == 24 { // STAP-A aggregation packet
			off := 1
			for off+2 <= len(payload) {
				sz := int(payload[off])<<8 | int(payload[off+1])
				off += 2
				if sz <= 0 || off+sz > len(payload) {
					break
				}
				inner := payload[off] & 0x1F
				if inner == 5 || inner == 7 {
					return true
				}
				off += sz
			}
		}
		return false
	case strings.Contains(mime, "vp8"):
		// RFC 7741 VP8 payload descriptor
		b0 := payload[0]
		idx := 1
		if (b0 & 0x80) != 0 { // X bit
			if idx >= len(payload) {
				return false
			}
			ext := payload[idx]
			idx++
			if (ext & 0x80) != 0 { // I bit (PictureID)
				if idx >= len(payload) {
					return false
				}
				if (payload[idx] & 0x80) != 0 {
					idx += 2
				} else {
					idx++
				}
			}
			if (ext & 0x40) != 0 { // L bit
				idx++
			}
			if (ext & 0x20) != 0 || (ext & 0x10) != 0 { // T or K bit
				idx++
			}
		}
		if idx >= len(payload) {
			return false
		}
		// Start of partition 0 (S=1) and bit 0 of VP8 frame tag == 0 means keyframe
		return (b0&0x10) != 0 && (payload[idx]&0x01) == 0
	case strings.Contains(mime, "vp9"):
		b0 := payload[0]
		isStart := (b0 & 0x08) != 0
		isInter := (b0 & 0x40) != 0
		return isStart && !isInter
	default:
		return false
	}
}

// ============================================================================
// Native Ingest (Annex-B H.264 Sample) Synchronized Delay Pacer
// ============================================================================

type timedSample struct {
	arrivedAt  time.Time
	data       []byte
	duration   time.Duration
	isKeyframe bool
}

type delayedSamplePacer struct {
	streamID     string
	track        *webrtc.TrackLocalStaticSample
	isVideo      bool
	onRequestIDR func()

	mu           sync.Mutex
	writeMu      sync.Mutex // serializes p.track.WriteSample across ReplayLastKeyframe and flushDue
	closed       bool
	targetDelay  time.Duration
	buf          []timedSample
	totalBytes   int
	needKeyframe bool
	lastKF       []byte
	notifyCh     chan struct{}
	stopCh       chan struct{}
}

func newDelayedSamplePacer(
	streamID string,
	track *webrtc.TrackLocalStaticSample,
	onRequestIDR func(),
	initialDelay time.Duration,
) *delayedSamplePacer {
	return newDelayedSamplePacerWithKind(streamID, track, true, onRequestIDR, initialDelay)
}

func newDelayedSamplePacerWithKind(
	streamID string,
	track *webrtc.TrackLocalStaticSample,
	isVideo bool,
	onRequestIDR func(),
	initialDelay time.Duration,
) *delayedSamplePacer {
	p := &delayedSamplePacer{
		streamID:     streamID,
		track:        track,
		isVideo:      isVideo,
		onRequestIDR: onRequestIDR,
		targetDelay:  clampDelay(initialDelay),
		notifyCh:     make(chan struct{}, 1),
		stopCh:       make(chan struct{}),
	}
	go p.run()
	return p
}

func (p *delayedSamplePacer) SetDelay(d time.Duration) {
	clamped := clampDelay(d)
	p.mu.Lock()
	prev := p.targetDelay
	p.targetDelay = clamped
	if p.isVideo && clamped < prev && prev-clamped >= fastForwardThreshold {
		p.needKeyframe = true
	}
	p.mu.Unlock()
	p.signal()
}

func (p *delayedSamplePacer) Push(data []byte, frame ingest.EncodedFrame) {
	if len(data) == 0 {
		return
	}
	cp := make([]byte, len(data))
	copy(cp, data)
	now := time.Now()

	p.mu.Lock()
	if p.closed {
		p.mu.Unlock()
		return
	}
	p.buf = append(p.buf, timedSample{
		arrivedAt:  now,
		data:       cp,
		duration:   frame.Duration,
		isKeyframe: frame.IsKeyframe,
	})
	p.totalBytes += len(cp)

	expireBefore := now.Add(-maxDelayWindow)
	dropCount := 0
	for dropCount < len(p.buf) && (p.totalBytes > maxDelayBufferBytes || p.buf[dropCount].arrivedAt.Before(expireBefore)) {
		p.totalBytes -= len(p.buf[dropCount].data)
		dropCount++
	}
	if dropCount > 0 {
		p.buf = append([]timedSample(nil), p.buf[dropCount:]...)
	}
	immediate := p.targetDelay == 0
	p.mu.Unlock()

	if immediate {
		p.signal()
	}
}

func (p *delayedSamplePacer) SeedKeyframe(kf []byte) {
	if !p.isVideo || len(kf) == 0 {
		return
	}
	p.mu.Lock()
	if !p.closed && len(p.lastKF) == 0 {
		p.lastKF = make([]byte, len(kf))
		copy(p.lastKF, kf)
	}
	p.mu.Unlock()
}

func (p *delayedSamplePacer) ReplayLastKeyframe() {
	if !p.isVideo {
		return
	}
	p.mu.Lock()
	if p.closed || len(p.lastKF) == 0 {
		p.mu.Unlock()
		return
	}
	kf := make([]byte, len(p.lastKF))
	copy(kf, p.lastKF)
	p.mu.Unlock()

	p.writeMu.Lock()
	_ = p.track.WriteSample(media.Sample{
		Data:     kf,
		Duration: time.Second / 30,
	})
	p.writeMu.Unlock()
}

func (p *delayedSamplePacer) signal() {
	select {
	case p.notifyCh <- struct{}{}:
	default:
	}
}

func (p *delayedSamplePacer) Close() {
	p.mu.Lock()
	if p.closed {
		p.mu.Unlock()
		return
	}
	p.closed = true
	p.buf = nil
	p.totalBytes = 0
	close(p.stopCh)
	p.mu.Unlock()
}

func (p *delayedSamplePacer) run() {
	ticker := time.NewTicker(syncPacerTick)
	defer ticker.Stop()

	for {
		select {
		case <-p.stopCh:
			return
		case <-p.notifyCh:
			p.flushDue()
		case <-ticker.C:
			p.flushDue()
		}
	}
}

func (p *delayedSamplePacer) flushDue() {
	var toEmit []timedSample
	var requestIDR bool

	now := time.Now()
	p.mu.Lock()
	if p.closed || len(p.buf) == 0 {
		p.mu.Unlock()
		return
	}
	cutoff := now.Add(-p.targetDelay)

	if p.buf[0].arrivedAt.Before(cutoff.Add(-fastForwardThreshold)) {
		if !p.isVideo {
			// Audio: every Opus packet is independent; drop stale packets up to cutoff - 40ms.
			keepFrom := 0
			audioFloor := cutoff.Add(-40 * time.Millisecond)
			for keepFrom < len(p.buf) && p.buf[keepFrom].arrivedAt.Before(audioFloor) {
				p.totalBytes -= len(p.buf[keepFrom].data)
				keepFrom++
			}
			if keepFrom > 0 {
				p.buf = append([]timedSample(nil), p.buf[keepFrom:]...)
			}
		} else {
			kfIdx := -1
			for i := len(p.buf) - 1; i >= 0; i-- {
				if p.buf[i].arrivedAt.After(cutoff) {
					continue
				}
				if p.buf[i].isKeyframe {
					kfIdx = i
					break
				}
			}
			if kfIdx > 0 {
				for i := 0; i < kfIdx; i++ {
					p.totalBytes -= len(p.buf[i].data)
				}
				p.buf = append([]timedSample(nil), p.buf[kfIdx:]...)
				p.needKeyframe = false
			} else if p.needKeyframe {
				p.needKeyframe = false
				requestIDR = true
			}
		}
	}

	maxBatch := 16
	if !p.isVideo {
		maxBatch = 32
	}
	emitCount := 0
	for emitCount < len(p.buf) && emitCount < maxBatch && !p.buf[emitCount].arrivedAt.After(cutoff) {
		p.totalBytes -= len(p.buf[emitCount].data)
		emitCount++
	}
	if emitCount > 0 {
		toEmit = make([]timedSample, emitCount)
		copy(toEmit, p.buf[:emitCount])
		remaining := len(p.buf) - emitCount
		if remaining == 0 {
			p.buf = p.buf[:0]
		} else {
			copy(p.buf, p.buf[emitCount:])
			p.buf = p.buf[:remaining]
		}
		if p.isVideo {
			for _, s := range toEmit {
				if s.isKeyframe && len(s.data) > 0 {
					p.lastKF = append(p.lastKF[:0], s.data...)
				}
			}
		}
	}
	p.mu.Unlock()

	if requestIDR && p.onRequestIDR != nil {
		p.onRequestIDR()
	}

	if len(toEmit) > 0 {
		p.writeMu.Lock()
		for _, item := range toEmit {
			if err := p.track.WriteSample(media.Sample{
				Data:     item.data,
				Duration: item.duration,
			}); err != nil && !errors.Is(err, io.ErrClosedPipe) {
				log.Printf("[sfu-sync] stream %s write delayed sample err: %v", p.streamID, err)
			}
		}
		p.writeMu.Unlock()
	}
}
