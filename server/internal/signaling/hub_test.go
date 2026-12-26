package signaling

import (
	"encoding/binary"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
	"github.com/pion/webrtc/v4"

	"astracast-core/internal/ingest"
	"astracast-core/internal/protocol"
	"astracast-core/internal/sfu"
)

func readEnvelope(t *testing.T, ws *websocket.Conn) protocol.Envelope {
	t.Helper()
	_ = ws.SetReadDeadline(time.Now().Add(5 * time.Second))
	_, data, err := ws.ReadMessage()
	if err != nil {
		t.Fatalf("read ws: %v", err)
	}
	var env protocol.Envelope
	if err := json.Unmarshal(data, &env); err != nil {
		t.Fatalf("unmarshal envelope: %v", err)
	}
	return env
}

func sendEnvelope(t *testing.T, ws *websocket.Conn, typ, reqID string, payload any) {
	t.Helper()
	b, err := protocol.MustMarshalEnvelope(typ, reqID, payload)
	if err != nil {
		t.Fatalf("marshal envelope: %v", err)
	}
	if err := ws.WriteMessage(websocket.TextMessage, b); err != nil {
		t.Fatalf("write ws: %v", err)
	}
}

func waitForType(t *testing.T, ws *websocket.Conn, want string) protocol.Envelope {
	t.Helper()
	deadline := time.Now().Add(6 * time.Second)
	for time.Now().Before(deadline) {
		env := readEnvelope(t, ws)
		if env.Type == want {
			return env
		}
	}
	t.Fatalf("timed out waiting for message type %q", want)
	return protocol.Envelope{}
}

func TestRoomLifecycleAndNativeIngestFanout(t *testing.T) {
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

	// 1. Host connects & creates a room
	hostWS, _, err := websocket.DefaultDialer.Dial(wsURL, nil)
	if err != nil {
		t.Fatalf("host dial: %v", err)
	}
	defer hostWS.Close()
	_ = waitForType(t, hostWS, "welcome")

	sendEnvelope(t, hostWS, "room.create", "r1", protocol.RoomCreateRequest{
		RoomName:    "猎户座观星室",
		DisplayName: "WindowsHost",
		Platform:    "windows",
	})
	env := waitForType(t, hostWS, "room.state")
	var snap protocol.RoomSnapshot
	if err := json.Unmarshal(env.Payload, &snap); err != nil {
		t.Fatal(err)
	}
	if len(snap.RoomCode) != 6 || len(snap.Members) != 1 {
		t.Fatalf("unexpected room snapshot: %+v", snap)
	}

	// 2. Viewer connects & joins the room
	viewerWS, _, err := websocket.DefaultDialer.Dial(wsURL, nil)
	if err != nil {
		t.Fatalf("viewer dial: %v", err)
	}
	defer viewerWS.Close()
	_ = waitForType(t, viewerWS, "welcome")

	sendEnvelope(t, viewerWS, "room.join", "j1", protocol.RoomJoinRequest{
		RoomCode:    snap.RoomCode,
		DisplayName: "iPhoneViewer",
		Platform:    "ios",
	})
	vEnv := waitForType(t, viewerWS, "room.state")
	var vSnap protocol.RoomSnapshot
	if err := json.Unmarshal(vEnv.Payload, &vSnap); err != nil {
		t.Fatal(err)
	}
	if len(vSnap.Members) != 2 {
		t.Fatalf("expected 2 members, got %d", len(vSnap.Members))
	}

	// 3. Host starts native_ingest 1080p60 stream
	sendEnvelope(t, hostWS, "stream.publish.start", "p1", protocol.PublishStartRequest{
		Title:          "RTX 4060 主显示器",
		SourceType:     "screen",
		Width:          1920,
		Height:         1080,
		FPS:            60,
		MaxBitrateKbps: 12000,
		Codec:          "H264",
		EncoderName:    "NVENC H.264",
		Mode:           "native_ingest",
	})
	pubEnv := waitForType(t, hostWS, "stream.publish.ready")
	var pubReady protocol.PublishReadyPayload
	if err := json.Unmarshal(pubEnv.Payload, &pubReady); err != nil {
		t.Fatal(err)
	}
	if pubReady.IngestAddr == "" || pubReady.IngestToken == "" {
		t.Fatalf("expected ingest addr and token, got %+v", pubReady)
	}

	// 4. Viewer subscribes and negotiates real WebRTC SDP Offer/Answer
	sendEnvelope(t, viewerWS, "stream.subscribe", "s1", protocol.StreamSubscribeRequest{
		StreamID: pubReady.Stream.StreamID,
	})
	offerEnv := waitForType(t, viewerWS, "webrtc.offer")
	var offerPayload protocol.WebRTCSDPPayload
	if err := json.Unmarshal(offerEnv.Payload, &offerPayload); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(offerPayload.SDP, "H264") {
		t.Fatalf("expected H264 in SFU offer SDP")
	}

	viewerPC, err := webrtc.NewPeerConnection(webrtc.Configuration{})
	if err != nil {
		t.Fatal(err)
	}
	defer viewerPC.Close()

	if err := viewerPC.SetRemoteDescription(webrtc.SessionDescription{
		Type: webrtc.SDPTypeOffer,
		SDP:  offerPayload.SDP,
	}); err != nil {
		t.Fatalf("viewer set remote offer: %v", err)
	}
	ans, err := viewerPC.CreateAnswer(nil)
	if err != nil {
		t.Fatalf("viewer create answer: %v", err)
	}
	if err := viewerPC.SetLocalDescription(ans); err != nil {
		t.Fatal(err)
	}

	sendEnvelope(t, viewerWS, "webrtc.answer", "a1", protocol.WebRTCSDPPayload{
		Role:     "subscribe",
		StreamID: pubReady.Stream.StreamID,
		Type:     "answer",
		SDP:      ans.SDP,
	})

	// Discovery beacons should reflect 1 room, 2 members, 1 active stream
	beacons := hub.DiscoveryBeacons()
	if len(beacons) != 1 || beacons[0].MemberCount != 2 || beacons[0].StreamingCount != 1 {
		t.Fatalf("unexpected discovery beacons: %+v", beacons)
	}
}

func TestWaitForIngestAndDetachedMobileBroadcast(t *testing.T) {
	sfuEngine, err := sfu.NewEngine(sfu.Config{})
	if err != nil {
		t.Fatalf("NewEngine: %v", err)
	}
	ingestSrv, err := ingest.NewServerWithAddr("0.0.0.0:0")
	if err != nil {
		t.Fatalf("ingest.NewServerWithAddr: %v", err)
	}
	defer ingestSrv.Close()

	hub := NewHub(HubConfig{ServerMode: "host", Port: 7788}, sfuEngine, ingestSrv)
	mux := http.NewServeMux()
	mux.HandleFunc("/ws", hub.HandleWS)
	ts := httptest.NewServer(mux)
	defer ts.Close()
	wsURL := "ws" + strings.TrimPrefix(ts.URL, "http") + "/ws"

	// 1. Viewer creates room
	viewerWS, _, err := websocket.DefaultDialer.Dial(wsURL, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer viewerWS.Close()
	_ = waitForType(t, viewerWS, "welcome")
	sendEnvelope(t, viewerWS, "room.create", "c1", protocol.RoomCreateRequest{
		RoomName:    "iOS跨应用测试",
		DisplayName: "PCViewer",
		Platform:    "windows",
	})
	env := waitForType(t, viewerWS, "room.state")
	var snap protocol.RoomSnapshot
	if err := json.Unmarshal(env.Payload, &snap); err != nil {
		t.Fatal(err)
	}

	// 2. iOS peer joins and arms WaitForIngest + DetachOnDisconnect stream
	iosWS, _, err := websocket.DefaultDialer.Dial(wsURL, nil)
	if err != nil {
		t.Fatal(err)
	}
	_ = waitForType(t, iosWS, "welcome")
	sendEnvelope(t, iosWS, "room.join", "j1", protocol.RoomJoinRequest{
		RoomCode:    snap.RoomCode,
		DisplayName: "iPhonePlayer",
		Platform:    "ios",
	})
	_ = waitForType(t, iosWS, "room.state")
	_ = waitForType(t, viewerWS, "room.state")

	sendEnvelope(t, iosWS, "stream.publish.start", "p1", protocol.PublishStartRequest{
		Title:              "iPhone 全系统画面",
		SourceType:         "screen",
		Width:              1920,
		Height:             1080,
		FPS:                60,
		MaxBitrateKbps:     8000,
		Codec:              "H264",
		EncoderName:        "iOS ReplayKit + VideoToolbox",
		Mode:               "native_ingest",
		WaitForIngest:      true,
		DetachOnDisconnect: true,
	})
	pubEnv := waitForType(t, iosWS, "stream.publish.ready")
	var pubReady protocol.PublishReadyPayload
	if err := json.Unmarshal(pubEnv.Payload, &pubReady); err != nil {
		t.Fatal(err)
	}
	if pubReady.IngestPort <= 0 || pubReady.IngestToken == "" {
		t.Fatalf("expected valid ingestPort and token, got %+v", pubReady)
	}

	// 3. Before TCP ingest connects, stream should be pending (not announced yet).
	if b := hub.DiscoveryBeacons(); len(b) != 1 || b[0].StreamingCount != 0 {
		t.Fatalf("expected 0 announced streams before ingest connects, got %+v", b)
	}

	// 4. Simulate iOS Broadcast Extension connecting to <host>:<ingestPort>
	conn, err := net.DialTimeout("tcp4", fmt.Sprintf("127.0.0.1:%d", pubReady.IngestPort), 2*time.Second)
	if err != nil {
		t.Fatalf("extension dial failed: %v", err)
	}
	tok := []byte(pubReady.IngestToken)
	var tokLen [2]byte
	binary.LittleEndian.PutUint16(tokLen[:], uint16(len(tok)))
	_, _ = conn.Write(tokLen[:])
	_, _ = conn.Write(tok)

	// Viewer should immediately receive room.state with the live stream!
	vEnv := waitForType(t, viewerWS, "room.state")
	var liveSnap protocol.RoomSnapshot
	if err := json.Unmarshal(vEnv.Payload, &liveSnap); err != nil {
		t.Fatal(err)
	}
	if len(liveSnap.Streams) != 1 || liveSnap.Streams[0].StreamID != pubReady.Stream.StreamID {
		t.Fatalf("expected 1 live stream after ingest connected, got %+v", liveSnap.Streams)
	}

	// 5. Simulate iOS main app suspended by iOS (WS drops) while ReplayKit extension keeps streaming!
	_ = iosWS.Close()
	vAfterDrop := waitForType(t, viewerWS, "room.state")
	var detachedSnap protocol.RoomSnapshot
	if err := json.Unmarshal(vAfterDrop.Payload, &detachedSnap); err != nil {
		t.Fatal(err)
	}
	if len(detachedSnap.Streams) != 1 {
		t.Fatalf("expected detached ReplayKit stream to stay alive after iOS WS disconnect, got %+v", detachedSnap.Streams)
	}

	// 6. Simulate user tapping Stop Broadcast in Control Center (TCP socket closes) -> stream cleans up!
	_ = conn.Close()
	vAfterStop := waitForType(t, viewerWS, "room.state")
	var finalSnap protocol.RoomSnapshot
	if err := json.Unmarshal(vAfterStop.Payload, &finalSnap); err != nil {
		t.Fatal(err)
	}
	if len(finalSnap.Streams) != 0 {
		t.Fatalf("expected 0 streams after extension disconnected, got %+v", finalSnap.Streams)
	}
}

func TestRoomChatAndHistorySync(t *testing.T) {
	sfuEngine, err := sfu.NewEngine(sfu.Config{})
	if err != nil {
		t.Fatalf("NewEngine: %v", err)
	}
	hub := NewHub(HubConfig{ServerMode: "host", Port: 7788}, sfuEngine, nil)
	mux := http.NewServeMux()
	mux.HandleFunc("/ws", hub.HandleWS)
	ts := httptest.NewServer(mux)
	defer ts.Close()
	wsURL := "ws" + strings.TrimPrefix(ts.URL, "http") + "/ws"

	p1, _, err := websocket.DefaultDialer.Dial(wsURL, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer p1.Close()
	_ = waitForType(t, p1, "welcome")
	sendEnvelope(t, p1, "room.join_or_create", "c1", protocol.RoomJoinRequest{
		RoomCode:    "KOA3RD",
		DisplayName: "PlayerRed",
		Platform:    "android",
	})
	_ = waitForType(t, p1, "room.state")

	// PlayerRed sends a !ban command in chat
	sendEnvelope(t, p1, "chat.send", "m1", protocol.ChatSendRequest{
		Text: "!ban 2",
	})
	chatEnv := waitForType(t, p1, "chat.message")
	var msg protocol.ChatMessage
	if err := json.Unmarshal(chatEnv.Payload, &msg); err != nil {
		t.Fatal(err)
	}
	if msg.SenderName != "PlayerRed" || msg.Text != "!ban 2" || msg.RoomCode != "KOA3RD" {
		t.Fatalf("unexpected chat message: %+v", msg)
	}

	// Late-joining member should immediately receive chatHistory in room.state
	p2, _, err := websocket.DefaultDialer.Dial(wsURL, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer p2.Close()
	_ = waitForType(t, p2, "welcome")
	sendEnvelope(t, p2, "room.join", "j2", protocol.RoomJoinRequest{
		RoomCode:    "KOA3RD",
		DisplayName: "PlayerBlue",
		Platform:    "ios",
	})
	var snap protocol.RoomSnapshot
	if err := json.Unmarshal(waitForType(t, p2, "room.state").Payload, &snap); err != nil {
		t.Fatal(err)
	}
	if len(snap.ChatHistory) != 1 || snap.ChatHistory[0].Text != "!ban 2" {
		t.Fatalf("expected chatHistory with 1 message, got %+v", snap.ChatHistory)
	}
}

func TestAstroDxDuelRoomStateAndSyncDelay(t *testing.T) {
	sfuEngine, err := sfu.NewEngine(sfu.Config{})
	if err != nil {
		t.Fatalf("NewEngine: %v", err)
	}
	hub := NewHub(HubConfig{ServerMode: "host", Port: 7788}, sfuEngine, nil)
	mux := http.NewServeMux()
	mux.HandleFunc("/ws", hub.HandleWS)
	ts := httptest.NewServer(mux)
	defer ts.Close()
	wsURL := "ws" + strings.TrimPrefix(ts.URL, "http") + "/ws"

	// 1. Host creates an AstroDX Duel Room
	hostWS, _, err := websocket.DefaultDialer.Dial(wsURL, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer hostWS.Close()
	_ = waitForType(t, hostWS, "welcome")
	sendEnvelope(t, hostWS, "room.create", "d1", protocol.RoomCreateRequest{
		RoomName:    "AstroDX 1v1 对决房",
		DisplayName: "AllenHost",
		Platform:    "windows",
		AstroDxDuel: true,
	})
	var snap protocol.RoomSnapshot
	if err := json.Unmarshal(waitForType(t, hostWS, "room.state").Payload, &snap); err != nil {
		t.Fatal(err)
	}
	if !snap.AstroDxDuel || snap.DuelState == nil || snap.DuelState.Phase != "GAMEPLAY" {
		t.Fatalf("expected AstroDX Duel room initialized, got %+v", snap)
	}

	// 2. Host publishes a stream and sets a 650ms SFU sync delay
	sendEnvelope(t, hostWS, "stream.publish.start", "p1", protocol.PublishStartRequest{
		Title: "AstroDX iPad",
		Mode:  "webrtc",
		Codec: "H264",
	})
	var pubReady protocol.PublishReadyPayload
	if err := json.Unmarshal(waitForType(t, hostWS, "stream.publish.ready").Payload, &pubReady); err != nil {
		t.Fatal(err)
	}
	_ = waitForType(t, hostWS, "room.state")

	sendEnvelope(t, hostWS, "stream.sync.set", "sy1", protocol.StreamSyncDelaysRequest{
		DelaysMs: map[string]int{pubReady.Stream.StreamID: 650},
	})
	ackEnv := waitForType(t, hostWS, "stream.sync.ack")
	if !strings.Contains(string(ackEnv.Payload), "650") {
		t.Fatalf("expected 650ms ack, got %s", string(ackEnv.Payload))
	}
	if st, ok := sfuEngine.GetStream(pubReady.Stream.StreamID); !ok || st.SyncDelayMs() != 650 {
		t.Fatalf("expected SFU stream delay 650ms, got ok=%v delay=%d", ok, st.SyncDelayMs())
	}

	// 3. Push detected song + final settlement results & switch to RESULTS phase
	resultsPhase := "RESULTS"
	sendEnvelope(t, hostWS, "duel.update", "u1", protocol.DuelUpdateRequest{
		Phase: &resultsPhase,
		Song: &protocol.DuelSongInfo{
			ChartID:    "DX_11741",
			ChartType:  "DX",
			Title:      "Cryptarithm",
			Artist:     "削除",
			Difficulty: "Master",
			Level:      "14.6",
			Charter:    "Safazhel",
		},
		Results: map[string]protocol.DuelPlayerResult{
			pubReady.Stream.StreamID: {
				StreamID:    pubReady.Stream.StreamID,
				PlayerName:  "Accerify",
				Achievement: 99.3735,
				Rank:        "SS",
				Critical:    679,
				Perfect:     252,
				Great:       23,
				Good:        3,
				Miss:        4,
				Early:       169,
				Late:        104,
				DxScore:     2564,
				ComboBadge:  "CLEAR",
			},
		},
	})
	_ = waitForType(t, hostWS, "duel.state")

	// 4. Late-joining spectator immediately gets full DuelState (Song + Results + SyncDelay)
	specWS, _, err := websocket.DefaultDialer.Dial(wsURL, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer specWS.Close()
	_ = waitForType(t, specWS, "welcome")
	sendEnvelope(t, specWS, "room.join", "j1", protocol.RoomJoinRequest{
		RoomCode:    snap.RoomCode,
		DisplayName: "Spectator1",
		Platform:    "android",
	})
	var specSnap protocol.RoomSnapshot
	if err := json.Unmarshal(waitForType(t, specWS, "room.state").Payload, &specSnap); err != nil {
		t.Fatal(err)
	}
	if !specSnap.AstroDxDuel || specSnap.DuelState == nil || specSnap.DuelState.Phase != "RESULTS" {
		t.Fatalf("expected RESULTS phase on late join, got %+v", specSnap.DuelState)
	}
	if specSnap.DuelState.Song == nil || specSnap.DuelState.Song.Title != "Cryptarithm" {
		t.Fatalf("expected Cryptarithm song on late join, got %+v", specSnap.DuelState.Song)
	}
	if res, ok := specSnap.DuelState.Results[pubReady.Stream.StreamID]; !ok || res.DxScore != 2564 || res.Critical != 679 {
		t.Fatalf("expected Accerify result with DX 2564 / Critical 679, got %+v", specSnap.DuelState.Results)
	}

	// 5. Reset round -> Round #2, GAMEPLAY, SFU delay reset to 0ms
	sendEnvelope(t, hostWS, "duel.reset", "rst1", protocol.DuelResetRequest{ClearSong: false})
	var rstDuel protocol.DuelState
	if err := json.Unmarshal(waitForType(t, specWS, "duel.state").Payload, &rstDuel); err != nil {
		t.Fatal(err)
	}
	if rstDuel.RoundNumber != 2 || rstDuel.Phase != "GAMEPLAY" || len(rstDuel.Results) != 0 {
		t.Fatalf("unexpected reset duel state: %+v", rstDuel)
	}
	if st, ok := sfuEngine.GetStream(pubReady.Stream.StreamID); !ok || st.SyncDelayMs() != 0 {
		t.Fatalf("expected SFU stream delay reset to 0ms, got %d", st.SyncDelayMs())
	}
}

func TestNativeAudioPreArmSyncDelayAndNoticeDedupe(t *testing.T) {
	sfuEngine, err := sfu.NewEngine(sfu.Config{})
	if err != nil {
		t.Fatalf("NewEngine: %v", err)
	}
	ingestSrv, err := ingest.NewServerWithAddr("127.0.0.1:0")
	if err != nil {
		t.Fatalf("ingest.NewServerWithAddr: %v", err)
	}
	defer ingestSrv.Close()

	hub := NewHub(HubConfig{ServerMode: "host", Port: 7788}, sfuEngine, ingestSrv)
	mux := http.NewServeMux()
	mux.HandleFunc("/ws", hub.HandleWS)
	ts := httptest.NewServer(mux)
	defer ts.Close()
	wsURL := "ws" + strings.TrimPrefix(ts.URL, "http") + "/ws"

	// Host creates duel room
	hostWS, _, err := websocket.DefaultDialer.Dial(wsURL, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer hostWS.Close()
	_ = waitForType(t, hostWS, "welcome")
	sendEnvelope(t, hostWS, "room.create", "c1", protocol.RoomCreateRequest{
		RoomName:    "音频与通知去重测试",
		DisplayName: "P1",
		Platform:    "android",
		AstroDxDuel: true,
	})
	var snap protocol.RoomSnapshot
	if err := json.Unmarshal(waitForType(t, hostWS, "room.state").Payload, &snap); err != nil {
		t.Fatal(err)
	}

	// Second player joins
	p2WS, _, err := websocket.DefaultDialer.Dial(wsURL, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer p2WS.Close()
	_ = waitForType(t, p2WS, "welcome")
	sendEnvelope(t, p2WS, "room.join", "j2", protocol.RoomJoinRequest{
		RoomCode:    snap.RoomCode,
		DisplayName: "P2",
		Platform:    "ios",
	})
	_ = waitForType(t, p2WS, "room.state")
	_ = waitForType(t, hostWS, "room.state")

	// P1 publishes native_ingest WITH audio -> SFU pre-arms Opus track so offer SDP immediately includes m=audio!
	sendEnvelope(t, hostWS, "stream.publish.start", "p1", protocol.PublishStartRequest{
		Title:          "P1 Android",
		Mode:           "native_ingest",
		Codec:          "H264",
		HasAudio:       true,
		AudioCodec:     "audio/opus",
		MaxBitrateKbps: 6000,
	})
	var pubReady protocol.PublishReadyPayload
	if err := json.Unmarshal(waitForType(t, hostWS, "stream.publish.ready").Payload, &pubReady); err != nil {
		t.Fatal(err)
	}
	sid1 := pubReady.Stream.StreamID
	if !pubReady.Stream.HasAudio {
		t.Fatalf("expected HasAudio=true on pre-armed native_ingest stream")
	}

	// Subscriber requesting synced=true immediately gets BOTH video and Opus audio in Offer SDP
	sendEnvelope(t, p2WS, "stream.subscribe", "s1", protocol.StreamSubscribeRequest{
		StreamID: sid1,
		Synced:   true,
	})
	var offer protocol.WebRTCSDPPayload
	if err := json.Unmarshal(waitForType(t, p2WS, "webrtc.offer").Payload, &offer); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(offer.SDP, "m=video") || !strings.Contains(offer.SDP, "m=audio") || !strings.Contains(strings.ToLower(offer.SDP), "opus") {
		t.Fatalf("expected both video and opus audio in synced offer SDP, got:\n%s", offer.SDP)
	}

	// Sync delay propagates cleanly to pre-armed video+audio pacers
	sendEnvelope(t, hostWS, "stream.sync.set", "sy1", protocol.StreamSyncDelaysRequest{
		DelaysMs: map[string]int{sid1: 420},
	})
	_ = waitForType(t, hostWS, "stream.sync.ack")
	_ = waitForType(t, p2WS, "duel.state")
	if st, ok := sfuEngine.GetStream(sid1); !ok || st.SyncDelayMs() != 420 {
		t.Fatalf("expected delay 420ms, got ok=%v delay=%d", ok, st.SyncDelayMs())
	}

	// Multi-difficulty DuelSongInfo + per-player difficulty clone cleanly
	sendEnvelope(t, hostWS, "duel.update", "u1", protocol.DuelUpdateRequest{
		Song: &protocol.DuelSongInfo{
			ChartID:    "DX_11461",
			ChartType:  "DX",
			Title:      "PRAVARGYAZOOQA",
			Difficulty: "Master",
			Level:      "14.4",
			Levels:     map[string]string{"Basic": "6.0", "Advanced": "7.8", "Expert": "12.7", "Master": "14.4"},
			Charters:   map[string]string{"Expert": "翠楼屋", "Master": "じゃこレモン"},
		},
		LivePlayers: map[string]protocol.DuelPlayerLive{
			sid1: {StreamID: sid1, PlayerName: "P1", Rate: 100.5, Difficulty: "Expert", Level: "12.7", ChartType: "DX", ScreenState: "PLAYING"},
		},
	})
	var dState protocol.DuelState
	if err := json.Unmarshal(waitForType(t, p2WS, "duel.state").Payload, &dState); err != nil {
		t.Fatal(err)
	}
	if dState.Song == nil || dState.Song.Levels["Expert"] != "12.7" || dState.LivePlayers[sid1].Difficulty != "Expert" {
		t.Fatalf("unexpected multi-diff duel state: %+v", dState)
	}

	// Notice deduplication: ChatOnly does NOT send duel.notice OS event; ExcludeStreamIDs skips excluded peer
	sendEnvelope(t, hostWS, "duel.notice", "n_chat", protocol.DuelNoticePayload{
		Stage:    "RESULTS_READY",
		Title:    "聊天总结",
		Body:     "#1 P1 100.5000%",
		ChatOnly: true,
		AlsoChat: true,
	})
	chatMsg := waitForType(t, p2WS, "chat.message")
	if !strings.Contains(string(chatMsg.Payload), "聊天总结") {
		t.Fatalf("expected chat.message for ChatOnly notice, got %s", string(chatMsg.Payload))
	}
	chatAck := waitForType(t, hostWS, "duel.notice.ack")
	if !strings.Contains(string(chatAck.Payload), `"wsTargets":0`) {
		t.Fatalf("expected ChatOnly ack with wsTargets=0, got %s", string(chatAck.Payload))
	}

	// Targeted broadcast excluding P1's stream only reaches P2
	sendEnvelope(t, hostWS, "duel.notice", "n_excl", protocol.DuelNoticePayload{
		Stage:            "RESULTS_READY",
		Title:            "去重通知",
		Body:             "仅发给未排除成员",
		ExcludeStreamIDs: []string{sid1},
	})
	ack := waitForType(t, hostWS, "duel.notice.ack")
	var ackMap map[string]any
	if err := json.Unmarshal(ack.Payload, &ackMap); err != nil {
		t.Fatal(err)
	}
	if wsCnt, _ := ackMap["wsTargets"].(float64); wsCnt != 1 {
		t.Fatalf("expected exactly 1 ws target (P2, excluding P1), got %+v", ackMap)
	}
	if nid, _ := ackMap["noticeId"].(string); nid == "" {
		t.Fatalf("expected auto-populated noticeId in ack, got %+v", ackMap)
	}
}
