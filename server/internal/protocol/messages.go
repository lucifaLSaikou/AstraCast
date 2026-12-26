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
	AstroDxDuel   bool   `json:"astrodxDuel,omitempty"`
}

// RoomJoinRequest joins an existing room via 6-character code.
type RoomJoinRequest struct {
	RoomCode    string `json:"roomCode"`
	DisplayName string `json:"displayName"`
	Platform    string `json:"platform"`
	Password    string `json:"password,omitempty"`
	AstroDxDuel bool   `json:"astrodxDuel,omitempty"`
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
	SyncDelayMs    int    `json:"syncDelayMs,omitempty"`
	ViewerCount    int    `json:"viewerCount"`
}

// DuelSongInfo describes the currently detected or selected AstroDX chart in a Duel room.
type DuelSongInfo struct {
	ChartID     string            `json:"chartId,omitempty"`
	ChartType   string            `json:"chartType,omitempty"` // DX | ST | CUSTOM
	Title       string            `json:"title"`
	Artist      string            `json:"artist,omitempty"`
	Difficulty  string            `json:"difficulty,omitempty"` // Basic | Advanced | Expert | Master | Re:Master
	Level       string            `json:"level,omitempty"`      // 14.6 | 13+
	Levels      map[string]string `json:"levels,omitempty"`     // all chart difficulty constants
	Charters    map[string]string `json:"charters,omitempty"`   // per-difficulty charter names
	Charter     string            `json:"charter,omitempty"`
	BPM         string            `json:"bpm,omitempty"`
	CoverURL    string            `json:"coverUrl,omitempty"`
	DetectedBy  string            `json:"detectedBy,omitempty"`
	UpdatedAtMs int64             `json:"updatedAtMs,omitempty"`
}

// DuelPlayerLive captures a player's live gameplay achievement, difficulty, screen phase, and sync offset.
type DuelPlayerLive struct {
	StreamID     string  `json:"streamId"`
	PlayerName   string  `json:"playerName"`
	Rate         float64 `json:"rate"`
	DeltaFrom101 float64 `json:"deltaFrom101"`
	DelayMs      int     `json:"delayMs"`
	Difficulty   string  `json:"difficulty,omitempty"`   // per-player difficulty (supports >2 players on different diffs)
	Level        string  `json:"level,omitempty"`        // per-player chart constant e.g. 14.4
	ChartType    string  `json:"chartType,omitempty"`    // DX | ST | CUSTOM
	ScreenState  string  `json:"screenState,omitempty"`  // IDLE | INTRO | PLAYING | RESULT
	StreamStatus string  `json:"streamStatus,omitempty"` // OK | RECONNECTING | SCORE_LOST | VIDEO_FROZEN | VIDEO_LOST
	PlayStartMs  int64   `json:"playStartMs,omitempty"`
	UpdatedAtMs  int64   `json:"updatedAtMs,omitempty"`
}

// DuelNoticePayload delivers stage action alerts to players via WebSocket and native OS notifications.
type DuelNoticePayload struct {
	NoticeID         string   `json:"noticeId,omitempty"`
	Stage            string   `json:"stage"` // READY_TO_START | PLAYER_SETTLED | RESULTS_READY | NEXT_ROUND_READY | STREAM_STALLED
	Title            string   `json:"title"`
	Body             string   `json:"body"`
	TargetPeerID     string   `json:"targetPeerId,omitempty"`
	TargetStreamID   string   `json:"targetStreamId,omitempty"`
	ExcludeStreamIDs []string `json:"excludeStreamIds,omitempty"`
	RoundNumber      int      `json:"roundNumber,omitempty"`
	AlsoChat         bool     `json:"alsoChat,omitempty"`
	ChatOnly         bool     `json:"chatOnly,omitempty"`
	TimestampMs      int64    `json:"timestampMs,omitempty"`
}

// DuelPlayerResult stores the parsed AstroDX settlement screen metrics for final ranking.
type DuelPlayerResult struct {
	StreamID    string  `json:"streamId"`
	PeerID      string  `json:"peerId,omitempty"`
	PlayerName  string  `json:"playerName"`
	Difficulty  string  `json:"difficulty,omitempty"`
	Level       string  `json:"level,omitempty"`
	Achievement float64 `json:"achievement"`
	Rank        string  `json:"rank"`
	Critical    int     `json:"critical"`
	Perfect     int     `json:"perfect"`
	Great       int     `json:"great"`
	Good        int     `json:"good"`
	Miss        int     `json:"miss"`
	Early       int     `json:"early"`
	Late        int     `json:"late"`
	DxScore     int     `json:"dxScore"`
	ComboBadge  string  `json:"comboBadge,omitempty"` // AP+ | AP | FC+ | FC | CLEAR
	UpdatedAtMs int64   `json:"updatedAtMs,omitempty"`
}

// DuelState holds synchronized AstroDX Duel Room state broadcast to all spectators and host renderers.
type DuelState struct {
	Phase              string                      `json:"phase"` // GAMEPLAY | RESULTS
	Song               *DuelSongInfo               `json:"song,omitempty"`
	LivePlayers        map[string]DuelPlayerLive   `json:"livePlayers,omitempty"`
	Results            map[string]DuelPlayerResult `json:"results,omitempty"`
	ResultsUntilMs     int64                       `json:"resultsUntilMs,omitempty"`
	SyncEnabled        bool                        `json:"syncEnabled"`
	StreamDelaysMs     map[string]int              `json:"streamDelaysMs,omitempty"`
	AudioFocusID       string                      `json:"audioFocusId,omitempty"`
	AudioMode          string                      `json:"audioMode,omitempty"` // SINGLE_FOCUS | MIX_SYNC
	HostRendererOn     bool                        `json:"hostRendererOn,omitempty"`
	HostRendererPeerID string                      `json:"hostRendererPeerId,omitempty"`
	RoundNumber        int                         `json:"roundNumber"`
	UpdatedAtMs        int64                       `json:"updatedAtMs"`
}

// DuelUpdateRequest merges partial state updates into the room's AstroDX Duel state.
type DuelUpdateRequest struct {
	Phase            *string                      `json:"phase,omitempty"`
	Song             *DuelSongInfo                `json:"song,omitempty"`
	ClearSong        bool                         `json:"clearSong,omitempty"`
	ClearLivePlayers bool                         `json:"clearLivePlayers,omitempty"`
	ClearResults     bool                         `json:"clearResults,omitempty"`
	LivePlayers      map[string]DuelPlayerLive    `json:"livePlayers,omitempty"`
	Results          map[string]DuelPlayerResult  `json:"results,omitempty"`
	ResultsUntilMs   *int64                       `json:"resultsUntilMs,omitempty"`
	SyncEnabled      *bool                        `json:"syncEnabled,omitempty"`
	StreamDelaysMs   map[string]int               `json:"streamDelaysMs,omitempty"`
	AudioFocusID     *string                      `json:"audioFocusId,omitempty"`
	AudioMode        *string                      `json:"audioMode,omitempty"`
	HostRendererOn   *bool                        `json:"hostRendererOn,omitempty"`
}

// DuelCommandRequest relays lightweight control triggers (e.g. manual re-sync) to the active AI renderer.
type DuelCommandRequest struct {
	Action string `json:"action"` // auto_sync | rescan_song
}

// DuelResetRequest resets scores, results, and sync delays for a new AstroDX duel round.
type DuelResetRequest struct {
	ClearSong bool `json:"clearSong,omitempty"`
}

// StreamSyncDelaysRequest updates per-stream SFU playback delay (0..12000ms) for synchronized multi-POV gameplay.
type StreamSyncDelaysRequest struct {
	DelaysMs map[string]int `json:"delaysMs"`
}

// RoomSnapshot captures the complete room state for synchronization.
type RoomSnapshot struct {
	RoomID      string        `json:"roomId"`
	RoomCode    string        `json:"roomCode"`
	RoomName    string        `json:"roomName"`
	HostPeerID  string        `json:"hostPeerId"`
	HasPass     bool          `json:"hasPassword"`
	AstroDxDuel bool          `json:"astrodxDuel,omitempty"`
	Members     []MemberInfo  `json:"members"`
	Streams     []StreamInfo  `json:"streams"`
	ChatHistory []ChatMessage `json:"chatHistory,omitempty"`
	DuelState   *DuelState    `json:"duelState,omitempty"`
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
	Synced   bool   `json:"synced,omitempty"`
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
	AstroDxDuel    bool   `json:"astrodxDuel,omitempty"`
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
