package signaling

import (
	"encoding/json"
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
