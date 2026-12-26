package sfu

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"log"
	"strings"
	"sync"
	"time"

	"github.com/pion/interceptor"
	"github.com/pion/rtcp"
	"github.com/pion/webrtc/v4"
	"github.com/pion/webrtc/v4/pkg/media"

	"astracast-core/internal/ingest"
	"astracast-core/internal/protocol"
)

const (
	minPLIInterval        = 350 * time.Millisecond
	waitTrackTimeout      = 8 * time.Second
	waitAudioTrackTimeout = 1500 * time.Millisecond
)

// Config configures the Pion WebRTC SFU API.
type Config struct {
	PublicIP   string
	UDPMinPort uint16
	UDPMaxPort uint16
	IceServers []protocol.IceServerConfig
}

// Engine manages WebRTC PeerConnections and zero-transcode stream fan-out.
type Engine struct {
	cfg     Config
	api     *webrtc.API
	iceCfgs []webrtc.ICEServer

	mu      sync.RWMutex
	streams map[string]*Stream
}

// NewEngine creates a tuned Pion WebRTC v4 SFU engine optimized for 1080p60 screen sharing.
func NewEngine(cfg Config) (*Engine, error) {
	m := &webrtc.MediaEngine{}

	// Register standard WebRTC codecs (H.264 Baseline/Constrained/Main/High with level-asymmetry-allowed=1,
	// VP8, VP9, AV1, Opus + proper RTX/NACK/PLI/TWCC pairings) for universal Windows/Android/iOS compatibility.
	if err := m.RegisterDefaultCodecs(); err != nil {
		return nil, fmt.Errorf("register default codecs: %w", err)
	}

	ir := &interceptor.Registry{}
	if err := webrtc.RegisterDefaultInterceptors(m, ir); err != nil {
		return nil, fmt.Errorf("register interceptors: %w", err)
	}

	se := webrtc.SettingEngine{}
	se.SetIncludeLoopbackCandidate(true)
	if cfg.PublicIP != "" {
		se.SetNAT1To1IPs([]string{cfg.PublicIP}, webrtc.ICECandidateTypeHost)
	}
	if cfg.UDPMinPort > 0 && cfg.UDPMaxPort >= cfg.UDPMinPort {
		if err := se.SetEphemeralUDPPortRange(cfg.UDPMinPort, cfg.UDPMaxPort); err != nil {
			return nil, fmt.Errorf("set udp port range: %w", err)
		}
	}
	// Favor fast connection teardown and responsive ICE on LAN/Wi-Fi transitions.
	se.SetICETimeouts(6*time.Second, 15*time.Second, 2*time.Second)

	api := webrtc.NewAPI(
		webrtc.WithMediaEngine(m),
		webrtc.WithInterceptorRegistry(ir),
		webrtc.WithSettingEngine(se),
	)

	var iceServers []webrtc.ICEServer
	for _, ic := range cfg.IceServers {
		iceServers = append(iceServers, webrtc.ICEServer{
			URLs:           ic.URLs,
			Username:       ic.Username,
			Credential:     ic.Credential,
			CredentialType: webrtc.ICECredentialTypePassword,
		})
	}

	return &Engine{
		cfg:     cfg,
		api:     api,
		iceCfgs: iceServers,
		streams: make(map[string]*Stream),
	}, nil
}

// Stream holds a single published screen share (video + optional synchronized audio) and fans out packets to any number of subscribers.
type Stream struct {
	ID               string
	Mode             string // "webrtc" | "native_ingest"
	Codec            string
	OnRequestIDR     func() // optional hook notified when a keyframe is requested
	OnSuggestBitrate func(kbps uint32)
	OnViewerCount    func(count int)
	OnAudioReady     func(codec string)

	mu               sync.RWMutex
	sampleWriteMu    sync.Mutex // serializes TrackLocalStaticSample.WriteSample (Pion H264Payloader is not goroutine-safe)
	audioWriteMu     sync.Mutex // serializes audioSampleTrack.WriteSample
	closed           bool
	pubPC            *webrtc.PeerConnection
	pubSSRC          webrtc.SSRC
	rtpTrack         *webrtc.TrackLocalStaticRTP
	sampleTrack      *webrtc.TrackLocalStaticSample
	audioRtpTrack    *webrtc.TrackLocalStaticRTP
	audioSampleTrack *webrtc.TrackLocalStaticSample
	pcmEnc           *PCMOpusEncoder
	expectAudio      bool
	trackReadyCh     chan struct{}
	trackReadySet    bool
	audioReadyCh     chan struct{}
	audioReadySet    bool
	subscribers      map[string]*subscriberSession // peerID -> session
	lastPLI          time.Time
	lastREMB         time.Time
	cachedConfig     []byte // cached Annex-B SPS/PPS for native_ingest
	cachedKeyframe   []byte // cached latest SPS+PPS+IDR for instant first frame on static screens

	// Synchronized delay playback support (for AstroDX Duel & KOA 3rd multi-POV gameplay sync)
	syncEnabled          bool
	syncDelay            time.Duration
	videoCodecCap        webrtc.RTPCodecCapability
	audioCodecCap        webrtc.RTPCodecCapability
	syncRtpTrack         *webrtc.TrackLocalStaticRTP
	syncAudioTrack       *webrtc.TrackLocalStaticRTP
	syncAudioSampleTrack *webrtc.TrackLocalStaticSample
	syncSampleTrack      *webrtc.TrackLocalStaticSample
	videoPacer           *delayedRTPPacer
	audioPacer           *delayedRTPPacer
	samplePacer          *delayedSamplePacer
	audioSamplePacer     *delayedSamplePacer
}

type subscriberSession struct {
	peerID string
	pc     *webrtc.PeerConnection
}

// CreateStream initializes a published stream slot in the SFU.
func (e *Engine) CreateStream(streamID, mode, codec string, onRequestIDR func(), onViewerCount func(int)) (*Stream, error) {
	if codec == "" {
		codec = "H264"
	}
	s := &Stream{
		ID:            streamID,
		Mode:          mode,
		Codec:         strings.ToUpper(codec),
		OnRequestIDR:  onRequestIDR,
		OnViewerCount: onViewerCount,
		trackReadyCh:  make(chan struct{}),
		audioReadyCh:  make(chan struct{}),
		subscribers:   make(map[string]*subscriberSession),
	}

	if mode == "native_ingest" {
		track, err := webrtc.NewTrackLocalStaticSample(
			webrtc.RTPCodecCapability{
				MimeType:  webrtc.MimeTypeH264,
				ClockRate: 90000,
			},
			"video-"+streamID,
			"astracast-"+streamID,
		)
		if err != nil {
			return nil, fmt.Errorf("create sample track: %w", err)
		}
		s.sampleTrack = track
		s.markTrackReadyLocked()
	}

	e.mu.Lock()
	e.streams[streamID] = s
	e.mu.Unlock()
	return s, nil
}

// GetStream retrieves an active stream by ID.
func (e *Engine) GetStream(streamID string) (*Stream, bool) {
	e.mu.RLock()
	s, ok := e.streams[streamID]
	e.mu.RUnlock()
	return s, ok
}

// RemoveStream tears down a stream and disconnects its publisher and all subscribers.
func (e *Engine) RemoveStream(streamID string) {
	e.mu.Lock()
	s, ok := e.streams[streamID]
	if ok {
		delete(e.streams, streamID)
	}
	e.mu.Unlock()
	if ok {
		s.Close()
	}
}

func (s *Stream) markTrackReadyLocked() {
	if !s.trackReadySet {
		s.trackReadySet = true
		close(s.trackReadyCh)
	}
}

func (s *Stream) markAudioReadyLocked() {
	if !s.audioReadySet {
		s.audioReadySet = true
		close(s.audioReadyCh)
	}
}

func (s *Stream) localTrack() webrtc.TrackLocal {
	s.mu.RLock()
	defer s.mu.RUnlock()
	if s.sampleTrack != nil {
		return s.sampleTrack
	}
	if s.rtpTrack != nil {
		return s.rtpTrack
	}
	return nil
}

func (s *Stream) localAudioTrack() webrtc.TrackLocal {
	s.mu.RLock()
	defer s.mu.RUnlock()
	if s.audioSampleTrack != nil {
		return s.audioSampleTrack
	}
	if s.audioRtpTrack == nil {
		return nil
	}
	return s.audioRtpTrack
}

// EnableNativeAudio pre-creates a 48kHz stereo Opus TrackLocalStaticSample on native_ingest streams
// so subscribers receive `m=audio` in their very first Offer SDP without renegotiation.
func (s *Stream) EnableNativeAudio() error {
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return errors.New("stream closed")
	}
	if s.audioSampleTrack == nil {
		t, err := webrtc.NewTrackLocalStaticSample(
			webrtc.RTPCodecCapability{
				MimeType:    webrtc.MimeTypeOpus,
				ClockRate:   OpusSampleRate,
				Channels:    OpusChannels,
				SDPFmtpLine: "minptime=10;useinbandfec=1;stereo=1;sprop-stereo=1",
			},
			"audio-"+s.ID,
			"astracast-"+s.ID,
		)
		if err != nil {
			s.mu.Unlock()
			return fmt.Errorf("create audio sample track: %w", err)
		}
		s.audioSampleTrack = t
		s.expectAudio = true
		if s.syncEnabled {
			s.ensureSyncTracksLocked()
		}
		s.markAudioReadyLocked()
	}
	onAudio := s.OnAudioReady
	s.mu.Unlock()

	if onAudio != nil {
		onAudio(webrtc.MimeTypeOpus)
	}
	return nil
}

// EnableSyncBuffering activates the keyframe-safe compressed RTP/Sample delay buffer on this stream.
func (s *Stream) EnableSyncBuffering() {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed {
		return
	}
	s.syncEnabled = true
	s.ensureSyncTracksLocked()
}

func (s *Stream) ensureSyncTracksLocked() {
	if s.closed {
		return
	}
	if s.sampleTrack != nil && s.syncSampleTrack == nil {
		t, err := webrtc.NewTrackLocalStaticSample(
			webrtc.RTPCodecCapability{
				MimeType:  webrtc.MimeTypeH264,
				ClockRate: 90000,
			},
			"sync-video-"+s.ID,
			"astracast-sync-"+s.ID,
		)
		if err == nil {
			s.syncSampleTrack = t
			s.samplePacer = newDelayedSamplePacer(s.ID, t, s.RequestKeyframe, s.syncDelay)
			if len(s.cachedKeyframe) > 0 {
				s.samplePacer.SeedKeyframe(s.cachedKeyframe)
			}
		}
	}
	if s.rtpTrack != nil && s.syncRtpTrack == nil && s.videoCodecCap.MimeType != "" {
		t, err := webrtc.NewTrackLocalStaticRTP(
			s.videoCodecCap,
			"sync-video-"+s.ID,
			"astracast-sync-"+s.ID,
		)
		if err == nil {
			s.syncRtpTrack = t
			s.videoPacer = newDelayedRTPPacer(s.ID, s.videoCodecCap.MimeType, true, s.videoCodecCap.ClockRate, t, s.RequestKeyframe, s.syncDelay)
		}
	}
	if s.audioSampleTrack != nil && s.syncAudioSampleTrack == nil {
		t, err := webrtc.NewTrackLocalStaticSample(
			webrtc.RTPCodecCapability{
				MimeType:    webrtc.MimeTypeOpus,
				ClockRate:   OpusSampleRate,
				Channels:    OpusChannels,
				SDPFmtpLine: "minptime=10;useinbandfec=1;stereo=1;sprop-stereo=1",
			},
			"sync-audio-"+s.ID,
			"astracast-sync-"+s.ID,
		)
		if err == nil {
			s.syncAudioSampleTrack = t
			s.audioSamplePacer = newDelayedSamplePacerWithKind(s.ID, t, false, nil, s.syncDelay)
		}
	}
	if s.audioRtpTrack != nil && s.syncAudioTrack == nil && s.audioCodecCap.MimeType != "" {
		t, err := webrtc.NewTrackLocalStaticRTP(
			s.audioCodecCap,
			"sync-audio-"+s.ID,
			"astracast-sync-"+s.ID,
		)
		if err == nil {
			s.syncAudioTrack = t
			s.audioPacer = newDelayedRTPPacer(s.ID, s.audioCodecCap.MimeType, false, s.audioCodecCap.ClockRate, t, nil, s.syncDelay)
		}
	}
}

func (s *Stream) localSyncTrack() webrtc.TrackLocal {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.syncEnabled = true
	s.ensureSyncTracksLocked()
	if s.syncSampleTrack != nil {
		return s.syncSampleTrack
	}
	if s.syncRtpTrack != nil {
		return s.syncRtpTrack
	}
	// Fallback to direct track if codec cap not yet populated
	if s.sampleTrack != nil {
		return s.sampleTrack
	}
	if s.rtpTrack != nil {
		return s.rtpTrack
	}
	return nil
}

func (s *Stream) localSyncAudioTrack() webrtc.TrackLocal {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.syncEnabled = true
	s.ensureSyncTracksLocked()
	if s.syncAudioSampleTrack != nil {
		return s.syncAudioSampleTrack
	}
	if s.syncAudioTrack != nil {
		return s.syncAudioTrack
	}
	if s.audioSampleTrack != nil {
		return s.audioSampleTrack
	}
	if s.audioRtpTrack != nil {
		return s.audioRtpTrack
	}
	return nil
}

func (s *Stream) getVideoPacer() *delayedRTPPacer {
	s.mu.RLock()
	p := s.videoPacer
	s.mu.RUnlock()
	return p
}

func (s *Stream) getAudioPacer() *delayedRTPPacer {
	s.mu.RLock()
	p := s.audioPacer
	s.mu.RUnlock()
	return p
}

// SetSyncDelay dynamically adjusts the synchronized video+audio delay (0..12000ms) for this stream.
func (s *Stream) SetSyncDelay(delayMs int) int {
	d := clampDelay(time.Duration(delayMs) * time.Millisecond)
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return 0
	}
	s.syncEnabled = true
	s.syncDelay = d
	s.ensureSyncTracksLocked()
	vp := s.videoPacer
	ap := s.audioPacer
	sp := s.samplePacer
	asp := s.audioSamplePacer
	s.mu.Unlock()

	if vp != nil {
		vp.SetDelay(d)
	}
	if ap != nil {
		ap.SetDelay(d)
	}
	if sp != nil {
		sp.SetDelay(d)
	}
	if asp != nil {
		asp.SetDelay(d)
	}
	return int(d / time.Millisecond)
}

// SyncDelayMs returns the active synchronized playback delay in milliseconds.
func (s *Stream) SyncDelayMs() int {
	s.mu.RLock()
	d := s.syncDelay
	s.mu.RUnlock()
	return int(d / time.Millisecond)
}

// SetStreamSyncDelay adjusts the synchronized playback delay for a stream by ID.
func (e *Engine) SetStreamSyncDelay(streamID string, delayMs int) (int, error) {
	s, ok := e.GetStream(streamID)
	if !ok {
		return 0, fmt.Errorf("stream %s not found", streamID)
	}
	return s.SetSyncDelay(delayMs), nil
}

func (s *Stream) expectsAudio() bool {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return s.expectAudio
}

// SetAudioReadyCallback registers a hook invoked when a synchronized audio track becomes active.
func (s *Stream) SetAudioReadyCallback(cb func(codec string)) {
	s.mu.Lock()
	s.OnAudioReady = cb
	s.mu.Unlock()
}

// ViewerCount returns the number of active subscribers watching this stream.
func (s *Stream) ViewerCount() int {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return len(s.subscribers)
}

// SetBitrateCallback sets a callback invoked when viewers report REMB bandwidth estimates.
func (s *Stream) SetBitrateCallback(cb func(kbps uint32)) {
	s.mu.Lock()
	s.OnSuggestBitrate = cb
	s.mu.Unlock()
}

// WriteNativeFrame pushes an Annex-B H.264 video frame (or dispatches Opus/PCM16 audio frames)
// from a native hardware ingest client directly to all subscribers.
func (s *Stream) WriteNativeFrame(frame ingest.EncodedFrame) {
	if frame.IsAudio() {
		s.WriteNativeAudio(frame)
		return
	}
	s.mu.Lock()
	if s.closed || s.sampleTrack == nil {
		s.mu.Unlock()
		return
	}
	if frame.IsConfig {
		s.cachedConfig = append(s.cachedConfig[:0], frame.Data...)
	}
	data := frame.Data
	if frame.IsKeyframe && len(s.cachedConfig) > 0 && !containsH264SPS(data) {
		merged := make([]byte, 0, len(s.cachedConfig)+len(data))
		merged = append(merged, s.cachedConfig...)
		merged = append(merged, data...)
		data = merged
	}
	if frame.IsKeyframe && len(data) > 0 {
		s.cachedKeyframe = append(s.cachedKeyframe[:0], data...)
	}
	track := s.sampleTrack
	sp := s.samplePacer
	s.mu.Unlock()

	if sp != nil {
		sp.Push(data, frame)
	}
	s.sampleWriteMu.Lock()
	err := track.WriteSample(media.Sample{
		Data:     data,
		Duration: frame.Duration,
	})
	s.sampleWriteMu.Unlock()
	if err != nil && !errors.Is(err, io.ErrClosedPipe) {
		log.Printf("[sfu] stream %s write sample error: %v", s.ID, err)
	}
}

// WriteNativeAudio writes Opus or PCM16 LE 48kHz stereo audio frames from native ingest
// to both direct and synchronized delay-buffered WebRTC Opus tracks.
func (s *Stream) WriteNativeAudio(frame ingest.EncodedFrame) {
	if len(frame.Data) == 0 {
		return
	}

	s.mu.RLock()
	hasTrack := s.audioSampleTrack != nil
	closed := s.closed
	s.mu.RUnlock()
	if closed {
		return
	}
	if !hasTrack {
		if err := s.EnableNativeAudio(); err != nil {
			log.Printf("[sfu] stream %s lazy EnableNativeAudio failed: %v", s.ID, err)
			return
		}
	}

	var opusPackets [][]byte
	dur := frame.Duration
	if dur <= 0 {
		dur = OpusFrameDuration
	}

	if frame.CodecID == ingest.CodecOpus {
		opusPackets = [][]byte{frame.Data}
	} else if frame.CodecID == ingest.CodecPCM16 {
		s.mu.Lock()
		enc := s.pcmEnc
		if enc == nil && !s.closed {
			var err error
			enc, err = NewPCMOpusEncoder()
			if err != nil {
				s.mu.Unlock()
				log.Printf("[sfu] stream %s create PCMOpusEncoder failed: %v", s.ID, err)
				return
			}
			s.pcmEnc = enc
		}
		s.mu.Unlock()
		if enc == nil {
			return
		}
		pkts, err := enc.FeedPCM16LE(frame.Data)
		if err != nil {
			log.Printf("[sfu] stream %s PCM->Opus encode warning: %v", s.ID, err)
		}
		if len(pkts) == 0 {
			return
		}
		opusPackets = pkts
		dur = OpusFrameDuration
	} else {
		return
	}

	s.mu.RLock()
	if s.closed {
		s.mu.RUnlock()
		return
	}
	track := s.audioSampleTrack
	asp := s.audioSamplePacer
	s.mu.RUnlock()

	for _, pkt := range opusPackets {
		if len(pkt) == 0 {
			continue
		}
		if asp != nil {
			asp.Push(pkt, ingest.EncodedFrame{
				Duration:    dur,
				IsAudioFlag: true,
				CodecID:     ingest.CodecOpus,
			})
		}
		if track != nil {
			s.audioWriteMu.Lock()
			err := track.WriteSample(media.Sample{
				Data:     pkt,
				Duration: dur,
			})
			s.audioWriteMu.Unlock()
			if err != nil && !errors.Is(err, io.ErrClosedPipe) {
				log.Printf("[sfu] stream %s write audio sample error: %v", s.ID, err)
			}
		}
	}
}

// ReplayCachedKeyframe writes the most recent Annex-B IDR frame to both direct and sync sampleTracks
// so late-joining viewers (including Flutter Duel Spectator Mode) get an instant picture even on static screens.
func (s *Stream) ReplayCachedKeyframe() {
	s.mu.RLock()
	if s.closed || s.sampleTrack == nil || len(s.cachedKeyframe) == 0 {
		s.mu.RUnlock()
		return
	}
	kf := make([]byte, len(s.cachedKeyframe))
	copy(kf, s.cachedKeyframe)
	track := s.sampleTrack
	syncTrack := s.syncSampleTrack
	sp := s.samplePacer
	s.mu.RUnlock()

	s.sampleWriteMu.Lock()
	_ = track.WriteSample(media.Sample{
		Data:     kf,
		Duration: time.Second / 30,
	})
	s.sampleWriteMu.Unlock()
	if sp != nil {
		sp.SeedKeyframe(kf)
		sp.ReplayLastKeyframe()
	} else if syncTrack != nil {
		s.sampleWriteMu.Lock()
		_ = syncTrack.WriteSample(media.Sample{
			Data:     kf,
			Duration: time.Second / 30,
		})
		s.sampleWriteMu.Unlock()
	}
}

// HandlePublisherOffer establishes the WebRTC ingestion PeerConnection for a WebRTC publisher (Android / iOS / Windows).
func (e *Engine) HandlePublisherOffer(
	streamID string,
	sdpOffer string,
	onICECandidate func(protocol.ICECandidateInit),
) (string, error) {
	s, ok := e.GetStream(streamID)
	if !ok {
		return "", fmt.Errorf("stream %s not found", streamID)
	}

	pc, err := e.api.NewPeerConnection(webrtc.Configuration{
		ICEServers: e.iceCfgs,
	})
	if err != nil {
		return "", fmt.Errorf("publisher pc: %w", err)
	}

	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		_ = pc.Close()
		return "", errors.New("stream already closed")
	}
	if s.pubPC != nil {
		_ = s.pubPC.Close()
	}
	s.pubPC = pc
	if sdpHasActiveAudio(sdpOffer) {
		s.expectAudio = true
	}
	s.mu.Unlock()

	pc.OnICECandidate(func(c *webrtc.ICECandidate) {
		if c == nil || onICECandidate == nil {
			return
		}
		ci := c.ToJSON()
		onICECandidate(protocol.ICECandidateInit{
			Candidate:        ci.Candidate,
			SDPMid:           ci.SDPMid,
			SDPMLineIndex:    ci.SDPMLineIndex,
			UsernameFragment: ci.UsernameFragment,
		})
	})

	pc.OnTrack(func(remote *webrtc.TrackRemote, receiver *webrtc.RTPReceiver) {
		codecCap := remote.Codec().RTPCodecCapability
		if remote.Kind() == webrtc.RTPCodecTypeAudio {
			log.Printf("[sfu] stream %s publisher AUDIO track active: mime=%s clock=%d ch=%d ssrc=%d",
				s.ID, codecCap.MimeType, codecCap.ClockRate, codecCap.Channels, remote.SSRC())

			localAudio, err := webrtc.NewTrackLocalStaticRTP(
				codecCap,
				"audio-"+s.ID,
				"astracast-"+s.ID,
			)
			if err != nil {
				log.Printf("[sfu] create audio rtp local track failed: %v", err)
				return
			}

			s.mu.Lock()
			s.audioCodecCap = codecCap
			s.audioRtpTrack = localAudio
			s.expectAudio = true
			if s.syncEnabled {
				s.ensureSyncTracksLocked()
			}
			s.markAudioReadyLocked()
			onAudio := s.OnAudioReady
			s.mu.Unlock()

			if onAudio != nil {
				onAudio(codecCap.MimeType)
			}

			rtpBuf := make([]byte, 1500)
			for {
				n, _, readErr := remote.Read(rtpBuf)
				if readErr != nil {
					if !errors.Is(readErr, io.EOF) {
						log.Printf("[sfu] stream %s publisher audio read ended: %v", s.ID, readErr)
					}
					return
				}
				if ap := s.getAudioPacer(); ap != nil {
					ap.Push(rtpBuf[:n])
				}
				if _, writeErr := localAudio.Write(rtpBuf[:n]); writeErr != nil && !errors.Is(writeErr, io.ErrClosedPipe) {
					log.Printf("[sfu] stream %s write audio rtp error: %v", s.ID, writeErr)
				}
			}
		}

		if remote.Kind() != webrtc.RTPCodecTypeVideo {
			return
		}
		log.Printf("[sfu] stream %s publisher track active: mime=%s fmtp=%s ssrc=%d",
			s.ID, codecCap.MimeType, codecCap.SDPFmtpLine, remote.SSRC())

		localTrack, err := webrtc.NewTrackLocalStaticRTP(
			codecCap,
			"video-"+s.ID,
			"astracast-"+s.ID,
		)
		if err != nil {
			log.Printf("[sfu] create rtp local track failed: %v", err)
			return
		}

		s.mu.Lock()
		s.videoCodecCap = codecCap
		s.rtpTrack = localTrack
		s.pubSSRC = remote.SSRC()
		if s.syncEnabled {
			s.ensureSyncTracksLocked()
		}
		s.markTrackReadyLocked()
		s.mu.Unlock()

		// Zero-transcode tight forwarding loop: directly relays RTP packets to all bound subscribers.
		rtpBuf := make([]byte, 1500)
		for {
			n, _, readErr := remote.Read(rtpBuf)
			if readErr != nil {
				if !errors.Is(readErr, io.EOF) {
					log.Printf("[sfu] stream %s publisher read ended: %v", s.ID, readErr)
				}
				return
			}
			if vp := s.getVideoPacer(); vp != nil {
				vp.Push(rtpBuf[:n])
			}
			if _, writeErr := localTrack.Write(rtpBuf[:n]); writeErr != nil && !errors.Is(writeErr, io.ErrClosedPipe) {
				log.Printf("[sfu] stream %s write rtp error: %v", s.ID, writeErr)
			}
		}
	})

	if err := pc.SetRemoteDescription(webrtc.SessionDescription{
		Type: webrtc.SDPTypeOffer,
		SDP:  sdpOffer,
	}); err != nil {
		return "", fmt.Errorf("publisher set remote desc: %w", err)
	}

	answer, err := pc.CreateAnswer(nil)
	if err != nil {
		return "", fmt.Errorf("publisher create answer: %w", err)
	}
	if err := pc.SetLocalDescription(answer); err != nil {
		return "", fmt.Errorf("publisher set local desc: %w", err)
	}

	// Briefly gather host ICE candidates into SDP to eliminate early trickle ICE races.
	select {
	case <-webrtc.GatheringCompletePromise(pc):
	case <-time.After(300 * time.Millisecond):
	}
	if ld := pc.LocalDescription(); ld != nil {
		return ld.SDP, nil
	}
	return answer.SDP, nil
}

// AddPublisherICE adds a trickle ICE candidate from the publisher.
func (e *Engine) AddPublisherICE(streamID string, cand protocol.ICECandidateInit) error {
	s, ok := e.GetStream(streamID)
	if !ok {
		return fmt.Errorf("stream %s not found", streamID)
	}
	s.mu.RLock()
	pc := s.pubPC
	s.mu.RUnlock()
	if pc == nil {
		return errors.New("publisher pc not ready")
	}
	return pc.AddICECandidate(webrtc.ICECandidateInit{
		Candidate:        cand.Candidate,
		SDPMid:           cand.SDPMid,
		SDPMLineIndex:    cand.SDPMLineIndex,
		UsernameFragment: cand.UsernameFragment,
	})
}

// CreateSubscriberOffer creates an outbound WebRTC PeerConnection for a viewer (zero-delay direct feed).
func (e *Engine) CreateSubscriberOffer(
	streamID string,
	viewerPeerID string,
	onICECandidate func(protocol.ICECandidateInit),
) (string, error) {
	return e.CreateSubscriberOfferWithSync(streamID, viewerPeerID, false, onICECandidate)
}

// CreateSubscriberOfferWithSync creates an outbound WebRTC PeerConnection for a viewer.
// When synced=true, the viewer receives the stream's SFU synchronized delay-buffered video+audio tracks.
func (e *Engine) CreateSubscriberOfferWithSync(
	streamID string,
	viewerPeerID string,
	synced bool,
	onICECandidate func(protocol.ICECandidateInit),
) (string, error) {
	s, ok := e.GetStream(streamID)
	if !ok {
		return "", fmt.Errorf("stream %s not found", streamID)
	}

	// Wait briefly if publisher just started negotiating its inbound track.
	select {
	case <-s.trackReadyCh:
	case <-time.After(waitTrackTimeout):
		return "", errors.New("timed out waiting for publisher video track")
	}

	var track webrtc.TrackLocal
	if synced {
		track = s.localSyncTrack()
	} else {
		track = s.localTrack()
	}
	if track == nil {
		return "", errors.New("stream has no active video track")
	}

	// If publisher negotiated an audio track, wait briefly so both video + synchronized audio are bundled into the same Offer.
	if s.expectsAudio() {
		select {
		case <-s.audioReadyCh:
		case <-time.After(waitAudioTrackTimeout):
		}
	}
	var audioTrack webrtc.TrackLocal
	if synced {
		audioTrack = s.localSyncAudioTrack()
	} else {
		audioTrack = s.localAudioTrack()
	}

	pc, err := e.api.NewPeerConnection(webrtc.Configuration{
		ICEServers: e.iceCfgs,
	})
	if err != nil {
		return "", fmt.Errorf("subscriber pc: %w", err)
	}

	rtpSender, err := pc.AddTrack(track)
	if err != nil {
		_ = pc.Close()
		return "", fmt.Errorf("subscriber add track: %w", err)
	}

	if audioTrack != nil {
		audioSender, aErr := pc.AddTrack(audioTrack)
		if aErr != nil {
			log.Printf("[sfu] stream %s subscriber add audio track warning: %v", streamID, aErr)
		} else {
			// Drain incoming RTCP packets on the audio sender to prevent internal buffer stalls.
			go func(sender *webrtc.RTPSender) {
				rtcpBuf := make([]byte, 1500)
				for {
					if _, _, rerr := sender.Read(rtcpBuf); rerr != nil {
						return
					}
				}
			}(audioSender)
		}
	}

	// Read incoming RTCP packets from viewer (PLI/FIR/REMB) and forward throttled feedback to publisher.
	go func() {
		rtcpBuf := make([]byte, 1500)
		for {
			n, _, readErr := rtpSender.Read(rtcpBuf)
			if readErr != nil {
				return
			}
			pkts, parseErr := rtcp.Unmarshal(rtcpBuf[:n])
			if parseErr != nil {
				continue
			}
			for _, p := range pkts {
				switch pkt := p.(type) {
				case *rtcp.PictureLossIndication, *rtcp.FullIntraRequest:
					s.RequestKeyframe()
				case *rtcp.ReceiverEstimatedMaximumBitrate:
					if pkt.Bitrate > 0 {
						s.ForwardBitrateEstimate(uint64(pkt.Bitrate))
					}
				}
			}
		}
	}()

	pc.OnICECandidate(func(c *webrtc.ICECandidate) {
		if c == nil || onICECandidate == nil {
			return
		}
		ci := c.ToJSON()
		onICECandidate(protocol.ICECandidateInit{
			Candidate:        ci.Candidate,
			SDPMid:           ci.SDPMid,
			SDPMLineIndex:    ci.SDPMLineIndex,
			UsernameFragment: ci.UsernameFragment,
		})
	})

	pc.OnConnectionStateChange(func(state webrtc.PeerConnectionState) {
		if state == webrtc.PeerConnectionStateConnected {
			// Immediately trigger an IDR keyframe and replay any cached native IDR for sub-200ms first frame!
			s.ReplayCachedKeyframe()
			s.RequestKeyframe()
			// Second safety replay 600ms later so Windows flutter_webrtc decoders that finish surface init
			// slightly after ICE Connected never freeze waiting for the next GOP!
			go func() {
				time.Sleep(600 * time.Millisecond)
				if pc.ConnectionState() == webrtc.PeerConnectionStateConnected {
					s.ReplayCachedKeyframe()
					s.RequestKeyframe()
				}
			}()
		} else if state == webrtc.PeerConnectionStateFailed || state == webrtc.PeerConnectionStateClosed {
			s.RemoveSubscriber(viewerPeerID)
		}
	})

	offer, err := pc.CreateOffer(nil)
	if err != nil {
		_ = pc.Close()
		return "", fmt.Errorf("subscriber create offer: %w", err)
	}
	if err := pc.SetLocalDescription(offer); err != nil {
		_ = pc.Close()
		return "", fmt.Errorf("subscriber set local desc: %w", err)
	}

	// Embed initial host/LAN ICE candidates directly in the Offer SDP so viewers connect in 1 RTT.
	select {
	case <-webrtc.GatheringCompletePromise(pc):
	case <-time.After(300 * time.Millisecond):
	}

	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		_ = pc.Close()
		return "", errors.New("stream closed")
	}
	if prev, exists := s.subscribers[viewerPeerID]; exists {
		_ = prev.pc.Close()
	}
	s.subscribers[viewerPeerID] = &subscriberSession{
		peerID: viewerPeerID,
		pc:     pc,
	}
	count := len(s.subscribers)
	s.mu.Unlock()

	if s.OnViewerCount != nil {
		s.OnViewerCount(count)
	}
	if ld := pc.LocalDescription(); ld != nil {
		return ld.SDP, nil
	}
	return offer.SDP, nil
}

// HandleSubscriberAnswer completes SDP negotiation for a viewer.
func (e *Engine) HandleSubscriberAnswer(streamID, viewerPeerID, sdpAnswer string) error {
	s, ok := e.GetStream(streamID)
	if !ok {
		return fmt.Errorf("stream %s not found", streamID)
	}
	s.mu.RLock()
	sub, exists := s.subscribers[viewerPeerID]
	s.mu.RUnlock()
	if !exists {
		return fmt.Errorf("subscriber %s not found on stream %s", viewerPeerID, streamID)
	}
	if err := sub.pc.SetRemoteDescription(webrtc.SessionDescription{
		Type: webrtc.SDPTypeAnswer,
		SDP:  sdpAnswer,
	}); err != nil {
		return fmt.Errorf("subscriber set remote answer: %w", err)
	}
	// Proactively request IDR once answer is applied.
	s.RequestKeyframe()
	return nil
}

// AddSubscriberICE adds a trickle ICE candidate from a viewer.
func (e *Engine) AddSubscriberICE(streamID, viewerPeerID string, cand protocol.ICECandidateInit) error {
	s, ok := e.GetStream(streamID)
	if !ok {
		return fmt.Errorf("stream %s not found", streamID)
	}
	s.mu.RLock()
	sub, exists := s.subscribers[viewerPeerID]
	s.mu.RUnlock()
	if !exists {
		return fmt.Errorf("subscriber %s not found", viewerPeerID)
	}
	return sub.pc.AddICECandidate(webrtc.ICECandidateInit{
		Candidate:        cand.Candidate,
		SDPMid:           cand.SDPMid,
		SDPMLineIndex:    cand.SDPMLineIndex,
		UsernameFragment: cand.UsernameFragment,
	})
}

// RemoveSubscriber removes a viewer from a stream and closes its PeerConnection.
func (s *Stream) RemoveSubscriber(viewerPeerID string) {
	s.mu.Lock()
	sub, exists := s.subscribers[viewerPeerID]
	if exists {
		delete(s.subscribers, viewerPeerID)
	}
	count := len(s.subscribers)
	s.mu.Unlock()

	if exists {
		_ = sub.pc.Close()
		if s.OnViewerCount != nil {
			s.OnViewerCount(count)
		}
	}
}

// RequestKeyframe throttles PLI/IDR requests to prevent encoder stalls when multiple viewers join simultaneously.
func (s *Stream) RequestKeyframe() {
	s.mu.Lock()
	if s.closed || time.Since(s.lastPLI) < minPLIInterval {
		s.mu.Unlock()
		return
	}
	s.lastPLI = time.Now()
	pubPC := s.pubPC
	ssrc := s.pubSSRC
	onIDR := s.OnRequestIDR
	s.mu.Unlock()

	if pubPC != nil && ssrc != 0 {
		_ = pubPC.WriteRTCP([]rtcp.Packet{
			&rtcp.PictureLossIndication{MediaSSRC: uint32(ssrc)},
		})
	}
	if onIDR != nil {
		onIDR()
	}
}

// ForwardBitrateEstimate relays viewer congestion control (REMB) back to the publisher so
// upload bitrate smoothly adapts to the bottleneck link (e.g. a 5 Mbps cloud relay egress).
func (s *Stream) ForwardBitrateEstimate(bitrateBps uint64) {
	s.mu.Lock()
	if s.closed || time.Since(s.lastREMB) < 500*time.Millisecond {
		s.mu.Unlock()
		return
	}
	s.lastREMB = time.Now()
	pubPC := s.pubPC
	ssrc := s.pubSSRC
	onBitrate := s.OnSuggestBitrate
	s.mu.Unlock()

	// Clamp minimum floor to 300 kbps so video stays alive under severe congestion.
	if bitrateBps < 300_000 {
		bitrateBps = 300_000
	}
	if pubPC != nil && ssrc != 0 {
		_ = pubPC.WriteRTCP([]rtcp.Packet{
			&rtcp.ReceiverEstimatedMaximumBitrate{
				Bitrate: float32(bitrateBps),
				SSRCs:   []uint32{uint32(ssrc)},
			},
		})
	}
	if onBitrate != nil {
		onBitrate(uint32(bitrateBps / 1000))
	}
}

// Close closes the publisher and all subscriber PeerConnections.
func (s *Stream) Close() {
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return
	}
	s.closed = true
	s.markTrackReadyLocked()
	s.markAudioReadyLocked()
	pubPC := s.pubPC
	s.pubPC = nil
	vp := s.videoPacer
	ap := s.audioPacer
	sp := s.samplePacer
	asp := s.audioSamplePacer
	s.videoPacer = nil
	s.audioPacer = nil
	s.samplePacer = nil
	s.audioSamplePacer = nil
	subs := make([]*subscriberSession, 0, len(s.subscribers))
	for k, v := range s.subscribers {
		subs = append(subs, v)
		delete(s.subscribers, k)
	}
	s.mu.Unlock()

	if vp != nil {
		vp.Close()
	}
	if ap != nil {
		ap.Close()
	}
	if sp != nil {
		sp.Close()
	}
	if asp != nil {
		asp.Close()
	}
	if pubPC != nil {
		_ = pubPC.Close()
	}
	for _, sub := range subs {
		_ = sub.pc.Close()
	}
}

// containsH264SPS scans Annex-B start codes to detect whether an SPS NAL unit (type 7) is already present.
func containsH264SPS(data []byte) bool {
	startCode3 := []byte{0x00, 0x00, 0x01}
	idx := 0
	for idx < len(data) {
		pos := bytes.Index(data[idx:], startCode3)
		if pos < 0 {
			break
		}
		nalIdx := idx + pos + 3
		if nalIdx < len(data) {
			nalType := data[nalIdx] & 0x1F
			if nalType == 7 {
				return true
			}
		}
		idx = nalIdx
	}
	return false
}

// sdpHasActiveAudio checks whether a publisher SDP offer declares an active send audio media section.
func sdpHasActiveAudio(sdp string) bool {
	inAudio := false
	hasAudio := false
	for _, rawLine := range strings.Split(sdp, "\n") {
		line := strings.TrimSpace(rawLine)
		if strings.HasPrefix(line, "m=") {
			inAudio = strings.HasPrefix(line, "m=audio ")
			if inAudio {
				hasAudio = true
			}
			continue
		}
		if inAudio && (line == "a=inactive" || line == "a=recvonly") {
			hasAudio = false
		}
	}
	return hasAudio
}
