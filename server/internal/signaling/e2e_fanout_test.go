package signaling

import (
	"encoding/binary"
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/gorilla/websocket"
	"github.com/pion/webrtc/v4"

	"astracast-core/internal/ingest"
	"astracast-core/internal/protocol"
	"astracast-core/internal/sfu"
)

// TestMultiViewer1080p60Fanout verifies that a single native_ingest H.264 stream
// pushed at 60fps is fanned out via WebRTC RTP to 3 simultaneous viewers with zero transcoding.
func TestMultiViewer1080p60Fanout(t *testing.T) {
	sfuEngine, err := sfu.NewEngine(sfu.Config{})
	if err != nil {
		t.Fatalf("NewEngine: %v", err)
	}
	ingestSrv, err := ingest.NewServer()
	if err != nil {
		t.Fatalf("ingest.NewServer: %v", err)
	}
	defer ingestSrv.Close()

	hub := NewHub(HubConfig{ServerMode: "host", Port: 7788}, sfuEngine, ingestSrv)
	mux := http.NewServeMux()
	mux.HandleFunc("/ws", hub.HandleWS)
	ts := httptest.NewServer(mux)
	defer ts.Close()

	wsURL := "ws" + strings.TrimPrefix(ts.URL, "http") + "/ws"

	// Host creates room
	hostWS, _, err := websocket.DefaultDialer.Dial(wsURL, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer hostWS.Close()
	_ = waitForType(t, hostWS, "welcome")

	sendEnvelope(t, hostWS, "room.create", "c1", protocol.RoomCreateRequest{
		RoomName:    "仙女座 1080p60 压测室",
		DisplayName: "RTX4060Host",
		Platform:    "windows",
	})
	var snap protocol.RoomSnapshot
	_ = json.Unmarshal(waitForType(t, hostWS, "room.state").Payload, &snap)

	// Host starts native_ingest stream
	sendEnvelope(t, hostWS, "stream.publish.start", "p1", protocol.PublishStartRequest{
		Title:          "主显示器 1080p60",
		SourceType:     "screen",
		Width:          1920,
		Height:         1080,
		FPS:            60,
		MaxBitrateKbps: 12000,
		Codec:          "H264",
		EncoderName:    "NVENC H.264",
		Mode:           "native_ingest",
	})
	var pubReady protocol.PublishReadyPayload
	_ = json.Unmarshal(waitForType(t, hostWS, "stream.publish.ready").Payload, &pubReady)

	// Connect 3 simultaneous viewers (Windows, iOS, Android) via real WebRTC PeerConnections
	const viewerCount = 3
	platforms := []string{"windows", "ios", "android"}
	var receivedPackets [viewerCount]atomic.Int64
	viewerConnected := make([]chan struct{}, viewerCount)
	viewerPCs := make([]*webrtc.PeerConnection, viewerCount)
	viewerWSs := make([]*websocket.Conn, viewerCount)

	for i := 0; i < viewerCount; i++ {
		idx := i
		viewerConnected[idx] = make(chan struct{})
		vws, _, err := websocket.DefaultDialer.Dial(wsURL, nil)
		if err != nil {
			t.Fatal(err)
		}
		viewerWSs[idx] = vws
		defer vws.Close()
		_ = waitForType(t, vws, "welcome")

		sendEnvelope(t, vws, "room.join", "j", protocol.RoomJoinRequest{
			RoomCode:    snap.RoomCode,
			DisplayName: "Viewer-" + platforms[idx],
			Platform:    platforms[idx],
		})
		_ = waitForType(t, vws, "room.state")

		sendEnvelope(t, vws, "stream.subscribe", "s", protocol.StreamSubscribeRequest{
			StreamID: pubReady.Stream.StreamID,
		})
		var offerPayload protocol.WebRTCSDPPayload
		_ = json.Unmarshal(waitForType(t, vws, "webrtc.offer").Payload, &offerPayload)

		viewerSE := webrtc.SettingEngine{}
		viewerSE.SetIncludeLoopbackCandidate(true)
		viewerME := &webrtc.MediaEngine{}
		_ = viewerME.RegisterDefaultCodecs()
		viewerAPI := webrtc.NewAPI(webrtc.WithMediaEngine(viewerME), webrtc.WithSettingEngine(viewerSE))
		pc, err := viewerAPI.NewPeerConnection(webrtc.Configuration{})
		if err != nil {
			t.Fatal(err)
		}
		viewerPCs[idx] = pc
		defer pc.Close()

		var connOnce atomic.Bool
		pc.OnConnectionStateChange(func(st webrtc.PeerConnectionState) {
			t.Logf("viewer %d (%s) pc state -> %s", idx, platforms[idx], st.String())
			if st == webrtc.PeerConnectionStateConnected && connOnce.CompareAndSwap(false, true) {
				close(viewerConnected[idx])
			}
		})
		pc.OnICEConnectionStateChange(func(st webrtc.ICEConnectionState) {
			t.Logf("viewer %d (%s) ice state -> %s", idx, platforms[idx], st.String())
		})

		pc.OnTrack(func(remote *webrtc.TrackRemote, _ *webrtc.RTPReceiver) {
			buf := make([]byte, 1500)
			for {
				if _, _, rerr := remote.Read(buf); rerr != nil {
					return
				}
				receivedPackets[idx].Add(1)
			}
		})

		if err := pc.SetRemoteDescription(webrtc.SessionDescription{
			Type: webrtc.SDPTypeOffer,
			SDP:  offerPayload.SDP,
		}); err != nil {
			t.Fatal(err)
		}
		ans, err := pc.CreateAnswer(nil)
		if err != nil {
			t.Fatal(err)
		}
		gatherDone := webrtc.GatheringCompletePromise(pc)
		if err := pc.SetLocalDescription(ans); err != nil {
			t.Fatal(err)
		}
		<-gatherDone
		sendEnvelope(t, vws, "webrtc.answer", "a", protocol.WebRTCSDPPayload{
			Role:     "subscribe",
			StreamID: pubReady.Stream.StreamID,
			Type:     "answer",
			SDP:      pc.LocalDescription().SDP,
		})

		// Pump trickle ICE & log any server errors in background
		go func(c *websocket.Conn, p *webrtc.PeerConnection, vIdx int) {
			for {
				_, data, err := c.ReadMessage()
				if err != nil {
					return
				}
				var env protocol.Envelope
				if json.Unmarshal(data, &env) == nil {
					if env.Type == "error" {
						t.Logf("viewer %d received server ERROR: %s", vIdx, string(env.Payload))
					} else if env.Type == "webrtc.ice" {
						var ic protocol.WebRTCICEPayload
						if json.Unmarshal(env.Payload, &ic) == nil {
							_ = p.AddICECandidate(webrtc.ICECandidateInit{
								Candidate:     ic.Candidate.Candidate,
								SDPMid:        ic.Candidate.SDPMid,
								SDPMLineIndex: ic.Candidate.SDPMLineIndex,
							})
						}
					}
				}
			}
		}(vws, pc, idx)
	}

	// Wait for all 3 viewers' DTLS/ICE WebRTC sessions to reach Connected
	for i := 0; i < viewerCount; i++ {
		select {
		case <-viewerConnected[i]:
		case <-time.After(5 * time.Second):
			t.Fatalf("viewer %d (%s) timed out connecting WebRTC", i, platforms[i])
		}
	}

	// Push 60 synthetic Annex-B H.264 frames over local TCP ingest at 60fps
	conn, err := net.DialTimeout("tcp4", pubReady.IngestAddr, 2*time.Second)
	if err != nil {
		t.Fatalf("ingest dial: %v", err)
	}
	defer conn.Close()

	tok := []byte(pubReady.IngestToken)
	var tokLen [2]byte
	binary.LittleEndian.PutUint16(tokLen[:], uint16(len(tok)))
	_, _ = conn.Write(tokLen[:])
	_, _ = conn.Write(tok)

	// Minimal valid Annex-B SPS + PPS + IDR NAL sequence
	spsPpsIdr := []byte{
		0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0xE0, 0x2A, 0x96, 0x52, 0x00, 0x78, 0x02, 0x27,
		0x00, 0x00, 0x00, 0x01, 0x68, 0xCE, 0x3C, 0x80,
		0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84, 0x21, 0xA0, 0x00, 0xFF, 0xEE,
	}

	for f := 0; f < 60; f++ {
		var hdr [ingest.FrameHeaderSize]byte
		binary.LittleEndian.PutUint32(hdr[0:4], ingest.FrameMagic)
		hdr[4] = ingest.FlagKeyframe | ingest.FlagCodecConfig
		binary.LittleEndian.PutUint32(hdr[8:12], uint32(len(spsPpsIdr)))
		binary.LittleEndian.PutUint32(hdr[12:16], 16667)
		if _, err := conn.Write(hdr[:]); err != nil {
			t.Fatal(err)
		}
		if _, err := conn.Write(spsPpsIdr); err != nil {
			t.Fatal(err)
		}
		time.Sleep(16 * time.Millisecond)
	}

	// Verify all 3 simultaneous viewers received real WebRTC RTP media packets
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		allOk := true
		for i := 0; i < viewerCount; i++ {
			if receivedPackets[i].Load() < 10 {
				allOk = false
			}
		}
		if allOk {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}

	for i := 0; i < viewerCount; i++ {
		got := receivedPackets[i].Load()
		if got < 10 {
			t.Fatalf("viewer %d (%s) received too few RTP packets: %d", i, platforms[i], got)
		}
		t.Logf("viewer %d (%s) received %d live WebRTC H.264 RTP packets", i, platforms[i], got)
	}
}
