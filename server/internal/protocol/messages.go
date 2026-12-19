package protocol

import "encoding/json"

// Envelope is the top-level JSON signaling frame sent over WebSocket.
type Envelope struct {
	Type      string          `json:"type"`
	RequestID string          `json:"requestId,omitempty"`
	Payload   json.RawMessage `json:"payload,omitempty"`
}

// IceServerConfig describes STUN/TURN servers provided to clients.
type IceServerConfig struct {
	URLs       []string `json:"urls"`
	Username   string   `json:"username,omitempty"`
	Credential string   `json:"credential,omitempty"`
}

// WelcomePayload is sent immediately upon WebSocket connection.
type WelcomePayload struct {
	PeerID     string            `json:"peerId"`
	ServerMode string            `json:"serverMode"`
	Version    string            `json:"version"`
	IceServers []IceServerConfig `json:"iceServers"`
	LocalIPs   []string          `json:"localIps,omitempty"`
	Port       int               `json:"port"`
}

// RoomCreateRequest creates a new AstraCast star-domain room.
type RoomCreateRequest struct {
	RoomName      string `json:"roomName"`
	DisplayName   string `json:"displayName"`
	Platform      string `json:"platform"`
	Password      string `json:"password,omitempty"`
	PreferredCode string `json:"preferredCode,omitempty"`
}

// RoomJoinRequest joins an existing room via 6-character code.
type RoomJoinRequest struct {
	RoomCode    string `json:"roomCode"`
	DisplayName string `json:"displayName"`
	Platform    string `json:"platform"`
	Password    string `json:"password,omitempty"`
}

// MemberInfo represents a connected user in a room.
type MemberInfo struct {
	PeerID      string `json:"peerId"`
	DisplayName string `json:"displayName"`
	Platform    string `json:"platform"` // windows | android | ios
	IsHost      bool   `json:"isHost"`
	JoinedAtMs  int64  `json:"joinedAtMs"`
}

// StreamInfo represents an active screen share stream in a room.
type StreamInfo struct {
	StreamID       string `json:"streamId"`
	PublisherID    string `json:"publisherId"`
	PublisherName  string `json:"publisherName"`
	PublisherPlat  string `json:"publisherPlatform"`
	Title          string `json:"title"`
	SourceType     string `json:"sourceType"` // screen | window
	Width          int    `json:"width"`
	Height         int    `json:"height"`
	FPS            int    `json:"fps"`
	MaxBitrateKbps int    `json:"maxBitrateKbps"`
	Codec          string `json:"codec"` // H264 | HEVC | VP8
	EncoderName    string `json:"encoderName,omitempty"`
	Mode           string `json:"mode"` // webrtc | native_ingest
	HasAudio       bool   `json:"hasAudio,omitempty"`
	AudioCodec     string `json:"audioCodec,omitempty"`
	ViewerCount    int    `json:"viewerCount"`
}

// RoomSnapshot captures the complete room state for synchronization.
type RoomSnapshot struct {
	RoomID      string        `json:"roomId"`
	RoomCode    string        `json:"roomCode"`
	RoomName    string        `json:"roomName"`
	HostPeerID  string        `json:"hostPeerId"`
	HasPass     bool          `json:"hasPassword"`
	Members     []MemberInfo  `json:"members"`
	Streams     []StreamInfo  `json:"streams"`
	ChatHistory []ChatMessage `json:"chatHistory,omitempty"`
}

// ChatSendRequest sends a room chat message or tournament bot command (e.g. "!ban 2").
type ChatSendRequest struct {
	Text        string `json:"text"`
	ClientMsgID string `json:"clientMsgId,omitempty"`
	IsSystem    bool   `json:"isSystem,omitempty"`
	Side        string `json:"side,omitempty"` // RED | BLUE | SYSTEM (optional hint from bot/host)
	DisplayName string `json:"displayName,omitempty"`
}

// ChatMessage represents a synchronized room chat entry broadcast to all members.
type ChatMessage struct {
	ID             string `json:"id"`
	RoomCode       string `json:"roomCode"`
	SenderPeerID   string `json:"senderPeerId"`
	SenderName     string `json:"senderName"`
	SenderPlatform string `json:"senderPlatform"`
	IsSystem       bool   `json:"isSystem,omitempty"`
	Side           string `json:"side,omitempty"`
	Text           string `json:"text"`
	TimestampMs    int64  `json:"timestampMs"`
}

// PublishStartRequest announces intent to start sharing screen.
type PublishStartRequest struct {
	Title              string `json:"title"`
	SourceType         string `json:"sourceType"`
	Width              int    `json:"width"`
	Height             int    `json:"height"`
	FPS                int    `json:"fps"`
	MaxBitrateKbps     int    `json:"maxBitrateKbps"`
	Codec              string `json:"codec"`
	EncoderName        string `json:"encoderName,omitempty"`
	Mode               string `json:"mode"`                         // webrtc | native_ingest
	HasAudio           bool   `json:"hasAudio,omitempty"`           // publisher intends to transmit synchronized audio track
	AudioCodec         string `json:"audioCodec,omitempty"`         // Opus | PCMU
	WaitForIngest      bool   `json:"waitForIngest,omitempty"`      // announce to room once TCP ingest connects
	DetachOnDisconnect bool   `json:"detachOnDisconnect,omitempty"` // keep live if mobile app WS suspends in background
}

// PublishReadyPayload acknowledges stream creation and provides ingest details if native_ingest.
type PublishReadyPayload struct {
	Stream      StreamInfo `json:"stream"`
	IngestAddr  string     `json:"ingestAddr,omitempty"`
	IngestPort  int        `json:"ingestPort,omitempty"`
	IngestToken string     `json:"ingestToken,omitempty"`
}

// PublishStopRequest stops an active screen share.
type PublishStopRequest struct {
	StreamID string `json:"streamId"`
}

// StreamSubscribeRequest subscribes a viewer to a published stream.
type StreamSubscribeRequest struct {
	StreamID string `json:"streamId"`
}

// StreamKeyframeRequest requests an immediate IDR keyframe for a stream.
type StreamKeyframeRequest struct {
	StreamID string `json:"streamId"`
}

// WebRTCSDPPayload carries SDP offers/answers for either publisher or subscriber sessions.
type WebRTCSDPPayload struct {
	Role     string `json:"role"` // publish | subscribe
	StreamID string `json:"streamId"`
	Type     string `json:"type"` // offer | answer
	SDP      string `json:"sdp"`
}

// ICECandidateInit matches standard RTCIceCandidateInit.
type ICECandidateInit struct {
	Candidate        string  `json:"candidate"`
	SDPMid           *string `json:"sdpMid,omitempty"`
	SDPMLineIndex    *uint16 `json:"sdpMLineIndex,omitempty"`
	UsernameFragment *string `json:"usernameFragment,omitempty"`
}

// WebRTCICEPayload carries trickle ICE candidates.
type WebRTCICEPayload struct {
	Role      string           `json:"role"` // publish | subscribe
	StreamID  string           `json:"streamId"`
	Candidate ICECandidateInit `json:"candidate"`
}

// PingPayload measures signaling RTT.
type PingPayload struct {
	ClientTsMs int64 `json:"clientTsMs"`
	ServerTsMs int64 `json:"serverTsMs,omitempty"`
}

// ErrorPayload reports structured errors to clients.
type ErrorPayload struct {
	Code    string `json:"code"`
	Message string `json:"message"`
}

// DiscoveryBeacon is broadcast over LAN UDP for zero-config room discovery.
type DiscoveryBeacon struct {
	Service        string `json:"service"`
	Version        string `json:"version"`
	RoomCode       string `json:"roomCode"`
	RoomName       string `json:"roomName"`
	HostName       string `json:"hostName"`
	HostIP         string `json:"hostIp"`
	WSPort         int    `json:"wsPort"`
	HasPassword    bool   `json:"hasPassword"`
	MemberCount    int    `json:"memberCount"`
	StreamingCount int    `json:"streamingCount"`
	TimestampMs    int64  `json:"timestampMs"`
}

// MustMarshalEnvelope creates a JSON-encoded Envelope.
func MustMarshalEnvelope(msgType, requestID string, payload any) ([]byte, error) {
	var raw json.RawMessage
	if payload != nil {
		b, err := json.Marshal(payload)
		if err != nil {
			return nil, err
		}
		raw = b
	}
	return json.Marshal(Envelope{
		Type:      msgType,
		RequestID: requestID,
		Payload:   raw,
	})
}
