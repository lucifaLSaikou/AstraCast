package bridge

import (
	"bufio"
	"bytes"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"sync"
	"time"

	"github.com/pion/interceptor"
	"github.com/pion/rtcp"
	"github.com/pion/webrtc/v4"
	"github.com/pion/webrtc/v4/pkg/media"

	"astracast-core/internal/ingest"
	"astracast-core/internal/protocol"
	"astracast-core/internal/sfu"
)

type bridgeCommand struct {
	Cmd        string                     `json:"cmd"` // start | answer | ice | keyframe | stop
	IceServers []protocol.IceServerConfig `json:"iceServers,omitempty"`
	HasAudio   bool                       `json:"hasAudio,omitempty"`
	SDP        string                     `json:"sdp,omitempty"`
	Candidate  *protocol.ICECandidateInit `json:"candidate,omitempty"`
}

type bridgeEvent struct {
	Event       string                     `json:"event"` // ready | ice | state | error
	IngestAddr  string                     `json:"ingestAddr,omitempty"`
	IngestToken string                     `json:"ingestToken,omitempty"`
	OfferSDP    string                     `json:"offerSdp,omitempty"`
	Candidate   *protocol.ICECandidateInit `json:"candidate,omitempty"`
	State       string                     `json:"state,omitempty"`
	Message     string                     `json:"message,omitempty"`
}

// RunEdgePush runs a lightweight stdin/stdout JSON-line WebRTC publisher bridge.
// It accepts Annex-B H.264 frames from the Windows C++20 DXGI+NVENC hardware encoder
// over loopback TCP and publishes them as a standard WebRTC H.264 track to any remote SFU.
func RunEdgePush() error {
	var outMu sync.Mutex
	emit := func(ev bridgeEvent) {
		b, err := json.Marshal(ev)
		if err != nil {
			return
		}
		outMu.Lock()
		_, _ = os.Stdout.Write(append(b, '\n'))
		outMu.Unlock()
	}

	ingestSrv, err := ingest.NewServer()
	if err != nil {
		emit(bridgeEvent{Event: "error", Message: fmt.Sprintf("ingest listen failed: %v", err)})
		return err
	}
	defer ingestSrv.Close()

	var (
		pc         *webrtc.PeerConnection
		ingestSess *ingest.Session
		cachedCfg  []byte
		cfgMu      sync.Mutex
	)

	cleanup := func() {
		if ingestSess != nil {
			ingestSrv.Unregister(ingestSess.Token)
			ingestSess = nil
		}
		if pc != nil {
			_ = pc.Close()
			pc = nil
		}
	}
	defer cleanup()

	scanner := bufio.NewScanner(os.Stdin)
	scanner.Buffer(make([]byte, 64*1024), 4*1024*1024)

	for scanner.Scan() {
		line := bytes.TrimSpace(scanner.Bytes())
		if len(line) == 0 {
			continue
		}
		var cmd bridgeCommand
		if err := json.Unmarshal(line, &cmd); err != nil {
			emit(bridgeEvent{Event: "error", Message: "invalid bridge command JSON"})
			continue
		}

		switch cmd.Cmd {
		case "start":
			cleanup()

			m := &webrtc.MediaEngine{}
			if err := m.RegisterDefaultCodecs(); err != nil {
				emit(bridgeEvent{Event: "error", Message: err.Error()})
				continue
			}
			ir := &interceptor.Registry{}
			if err := webrtc.RegisterDefaultInterceptors(m, ir); err != nil {
				emit(bridgeEvent{Event: "error", Message: err.Error()})
				continue
			}
			se := webrtc.SettingEngine{}
			se.SetIncludeLoopbackCandidate(true)
			api := webrtc.NewAPI(
				webrtc.WithMediaEngine(m),
				webrtc.WithInterceptorRegistry(ir),
				webrtc.WithSettingEngine(se),
			)

			var iceCfgs []webrtc.ICEServer
			for _, ic := range cmd.IceServers {
				iceCfgs = append(iceCfgs, webrtc.ICEServer{
					URLs:           ic.URLs,
					Username:       ic.Username,
					Credential:     ic.Credential,
					CredentialType: webrtc.ICECredentialTypePassword,
				})
			}

			newPC, err := api.NewPeerConnection(webrtc.Configuration{ICEServers: iceCfgs})
			if err != nil {
				emit(bridgeEvent{Event: "error", Message: err.Error()})
				continue
			}
			pc = newPC

			track, err := webrtc.NewTrackLocalStaticSample(
				webrtc.RTPCodecCapability{
					MimeType:  webrtc.MimeTypeH264,
					ClockRate: 90000,
				},
				"video-edge",
				"astracast-edge",
			)
			if err != nil {
				emit(bridgeEvent{Event: "error", Message: err.Error()})
				continue
			}

			sender, err := pc.AddTrack(track)
			if err != nil {
				emit(bridgeEvent{Event: "error", Message: err.Error()})
				continue
			}

			var (
				audioTrack *webrtc.TrackLocalStaticSample
				pcmEnc     *sfu.PCMOpusEncoder
				audioMu    sync.Mutex
			)
			if cmd.HasAudio {
				at, aErr := webrtc.NewTrackLocalStaticSample(
					webrtc.RTPCodecCapability{
						MimeType:    webrtc.MimeTypeOpus,
						ClockRate:   sfu.OpusSampleRate,
						Channels:    sfu.OpusChannels,
						SDPFmtpLine: "minptime=10;useinbandfec=1;stereo=1;sprop-stereo=1",
					},
					"audio-edge",
					"astracast-edge",
				)
				if aErr == nil {
					if aSender, sErr := pc.AddTrack(at); sErr == nil {
						audioTrack = at
						pcmEnc, _ = sfu.NewPCMOpusEncoder()
						go func(s *webrtc.RTPSender) {
							buf := make([]byte, 1500)
							for {
								if _, _, rerr := s.Read(buf); rerr != nil {
									return
								}
							}
						}(aSender)
					}
				}
			}

			tokenBytes := make([]byte, 16)
			_, _ = rand.Read(tokenBytes)
			token := hex.EncodeToString(tokenBytes)

			sess := &ingest.Session{
				StreamID: "edge",
				Token:    token,
				OnFrame: func(frame ingest.EncodedFrame) {
					if frame.IsAudio() {
						if audioTrack == nil {
							return
						}
						if frame.CodecID == ingest.CodecOpus {
							dur := frame.Duration
							if dur <= 0 {
								dur = sfu.OpusFrameDuration
							}
							audioMu.Lock()
							_ = audioTrack.WriteSample(media.Sample{Data: frame.Data, Duration: dur})
							audioMu.Unlock()
						} else if frame.CodecID == ingest.CodecPCM16 && pcmEnc != nil {
							pkts, pErr := pcmEnc.FeedPCM16LE(frame.Data)
							if pErr == nil {
								audioMu.Lock()
								for _, pkt := range pkts {
									_ = audioTrack.WriteSample(media.Sample{Data: pkt, Duration: sfu.OpusFrameDuration})
								}
								audioMu.Unlock()
							}
						}
						return
					}

					cfgMu.Lock()
					if frame.IsConfig {
						cachedCfg = append(cachedCfg[:0], frame.Data...)
					}
					data := frame.Data
					if frame.IsKeyframe && len(cachedCfg) > 0 && !containsSPS(data) {
						merged := make([]byte, 0, len(cachedCfg)+len(data))
						merged = append(merged, cachedCfg...)
						merged = append(merged, data...)
						data = merged
					}
					cfgMu.Unlock()

					if werr := track.WriteSample(media.Sample{
						Data:     data,
						Duration: frame.Duration,
					}); werr != nil && !errors.Is(werr, io.ErrClosedPipe) {
						// Ignore transient write before DTLS completes
					}
				},
			}
			ingestSess = sess
			ingestSrv.Register(sess)

			// Forward RTCP PLI/FIR/REMB from remote SFU directly to local C++20 NVENC encoder!
			go func(s *webrtc.RTPSender, is *ingest.Session) {
				buf := make([]byte, 1500)
				for {
					n, _, rerr := s.Read(buf)
					if rerr != nil {
						return
					}
					pkts, perr := rtcp.Unmarshal(buf[:n])
					if perr != nil {
						continue
					}
					for _, p := range pkts {
						switch pkt := p.(type) {
						case *rtcp.PictureLossIndication, *rtcp.FullIntraRequest:
							is.RequestKeyframe()
						case *rtcp.ReceiverEstimatedMaximumBitrate:
							if pkt.Bitrate > 0 {
								kbps := uint32(pkt.Bitrate / 1000)
								if kbps < 400 {
									kbps = 400
								}
								is.SuggestBitrateKbps(kbps)
							}
						}
					}
				}
			}(sender, sess)

			pc.OnICECandidate(func(c *webrtc.ICECandidate) {
				if c == nil {
					return
				}
				ci := c.ToJSON()
				emit(bridgeEvent{
					Event: "ice",
					Candidate: &protocol.ICECandidateInit{
						Candidate:        ci.Candidate,
						SDPMid:           ci.SDPMid,
						SDPMLineIndex:    ci.SDPMLineIndex,
						UsernameFragment: ci.UsernameFragment,
					},
				})
			})

			pc.OnConnectionStateChange(func(st webrtc.PeerConnectionState) {
				emit(bridgeEvent{Event: "state", State: st.String()})
				if st == webrtc.PeerConnectionStateConnected {
					sess.RequestKeyframe()
				}
			})

			offer, err := pc.CreateOffer(nil)
			if err != nil {
				emit(bridgeEvent{Event: "error", Message: err.Error()})
				continue
			}
			gatherDone := webrtc.GatheringCompletePromise(pc)
			if err := pc.SetLocalDescription(offer); err != nil {
				emit(bridgeEvent{Event: "error", Message: err.Error()})
				continue
			}
			select {
			case <-gatherDone:
			case <-time.After(1500 * time.Millisecond):
			}

			offerSDP := offer.SDP
			if ld := pc.LocalDescription(); ld != nil {
				offerSDP = ld.SDP
			}
			emit(bridgeEvent{
				Event:       "ready",
				IngestAddr:  ingestSrv.Addr(),
				IngestToken: token,
				OfferSDP:    offerSDP,
			})

		case "answer":
			if pc != nil && cmd.SDP != "" {
				if err := pc.SetRemoteDescription(webrtc.SessionDescription{
					Type: webrtc.SDPTypeAnswer,
					SDP:  cmd.SDP,
				}); err != nil {
					emit(bridgeEvent{Event: "error", Message: fmt.Sprintf("set answer failed: %v", err)})
				} else if ingestSess != nil {
					ingestSess.RequestKeyframe()
				}
			}

		case "ice":
			if pc != nil && cmd.Candidate != nil && cmd.Candidate.Candidate != "" {
				_ = pc.AddICECandidate(webrtc.ICECandidateInit{
					Candidate:        cmd.Candidate.Candidate,
					SDPMid:           cmd.Candidate.SDPMid,
					SDPMLineIndex:    cmd.Candidate.SDPMLineIndex,
					UsernameFragment: cmd.Candidate.UsernameFragment,
				})
			}

		case "keyframe":
			if ingestSess != nil {
				ingestSess.RequestKeyframe()
			}

		case "stop":
			cleanup()
			return nil
		}
	}
	return nil
}

func containsSPS(data []byte) bool {
	sc := []byte{0x00, 0x00, 0x01}
	idx := 0
	for idx < len(data) {
		pos := bytes.Index(data[idx:], sc)
		if pos < 0 {
			break
		}
		nalIdx := idx + pos + 3
		if nalIdx < len(data) && (data[nalIdx]&0x1F) == 7 {
			return true
		}
		idx = nalIdx
	}
	return false
}
