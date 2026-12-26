package signaling

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"log"
	"net/http"
	"strings"
	"sync"
	"time"

	"github.com/gorilla/websocket"

	"astracast-core/internal/discovery"
	"astracast-core/internal/ingest"
	"astracast-core/internal/protocol"
	"astracast-core/internal/sfu"
)

const (
	Version    = "1.0.0"
	codeChars  = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
	writeWait  = 10 * time.Second
	pongWait   = 45 * time.Second
	pingPeriod = 20 * time.Second
)

var upgrader = websocket.Upgrader{
	ReadBufferSize:  16 * 1024,
	WriteBufferSize: 16 * 1024,
	CheckOrigin:     func(r *http.Request) bool { return true },
}

// HubConfig defines runtime parameters for the signaling hub.
type HubConfig struct {
	ServerMode string // "host" | "relay"
	Port       int
	IceServers []protocol.IceServerConfig
}

type peerConn struct {
	id          string
	displayName string
	platform    string
	roomCode    string
	ws          *websocket.Conn
	sendCh      chan []byte
	sendMu      sync.RWMutex
	closed      bool
}

func (p *peerConn) sendJSON(msgType, reqID string, payload any) {
	b, err := protocol.MustMarshalEnvelope(msgType, reqID, payload)
	if err != nil {
		return
	}
	p.sendMu.RLock()
	defer p.sendMu.RUnlock()
	if p.closed {
		return
	}
	select {
	case p.sendCh <- b:
	default:
		log.Printf("[hub] peer %s send buffer full, dropping %s", p.id, msgType)
	}
}

func (p *peerConn) close() {
	p.sendMu.Lock()
	if p.closed {
		p.sendMu.Unlock()
		return
	}
	p.closed = true
	close(p.sendCh)
	p.sendMu.Unlock()
	_ = p.ws.Close()
}

type activeStream struct {
	info               protocol.StreamInfo
	ingestToken        string
	ingestSess         *ingest.Session
	pending            bool
	detachOnDisconnect bool
}

type room struct {
	id          string
	code        string
	name        string
	password    string
	hostPeerID  string
	astrodxDuel bool
	members     map[string]*peerConn
	joinedAt    map[string]int64
	streams     map[string]*activeStream
	chatHistory []protocol.ChatMessage
	duel        *protocol.DuelState
}

func newDefaultDuelState() *protocol.DuelState {
	return &protocol.DuelState{
		Phase:          "GAMEPLAY",
		LivePlayers:    make(map[string]protocol.DuelPlayerLive),
		Results:        make(map[string]protocol.DuelPlayerResult),
		SyncEnabled:    true,
		StreamDelaysMs: make(map[string]int),
		AudioMode:      "SINGLE_FOCUS",
		RoundNumber:    1,
		UpdatedAtMs:    time.Now().UnixMilli(),
	}
}

func cloneDuelState(src *protocol.DuelState) *protocol.DuelState {
	if src == nil {
		return nil
	}
	cp := *src
	if src.Song != nil {
		s := *src.Song
		if src.Song.Levels != nil {
			s.Levels = make(map[string]string, len(src.Song.Levels))
			for k, v := range src.Song.Levels {
				s.Levels[k] = v
			}
		}
		if src.Song.Charters != nil {
			s.Charters = make(map[string]string, len(src.Song.Charters))
			for k, v := range src.Song.Charters {
				s.Charters[k] = v
			}
		}
		cp.Song = &s
	}
	cp.LivePlayers = make(map[string]protocol.DuelPlayerLive, len(src.LivePlayers))
	for k, v := range src.LivePlayers {
		cp.LivePlayers[k] = v
	}
	cp.Results = make(map[string]protocol.DuelPlayerResult, len(src.Results))
	for k, v := range src.Results {
		cp.Results[k] = v
	}
	cp.StreamDelaysMs = make(map[string]int, len(src.StreamDelaysMs))
	for k, v := range src.StreamDelaysMs {
		cp.StreamDelaysMs[k] = v
	}
	return &cp
}

func (r *room) snapshot() protocol.RoomSnapshot {
	members := make([]protocol.MemberInfo, 0, len(r.members))
	for id, m := range r.members {
		members = append(members, protocol.MemberInfo{
			PeerID:      id,
			DisplayName: m.displayName,
			Platform:    m.platform,
			IsHost:      id == r.hostPeerID,
			JoinedAtMs:  r.joinedAt[id],
		})
	}
	streams := make([]protocol.StreamInfo, 0, len(r.streams))
	for _, st := range r.streams {
		if st.pending {
			continue
		}
		streams = append(streams, st.info)
	}
	history := make([]protocol.ChatMessage, len(r.chatHistory))
	copy(history, r.chatHistory)
	return protocol.RoomSnapshot{
		RoomID:      r.id,
		RoomCode:    r.code,
		RoomName:    r.name,
		HostPeerID:  r.hostPeerID,
		HasPass:     r.password != "",
		AstroDxDuel: r.astrodxDuel,
		Members:     members,
		Streams:     streams,
		ChatHistory: history,
		DuelState:   cloneDuelState(r.duel),
	}
}

// Hub coordinates WebSocket clients, rooms, SFU streams, and local native ingest.
type Hub struct {
	cfg    HubConfig
	sfu    *sfu.Engine
	ingest *ingest.Server

	mu    sync.RWMutex
	peers map[string]*peerConn
	rooms map[string]*room // roomCode -> room
}

// NewHub constructs a Hub backed by the given SFU engine and optional local ingest server.
func NewHub(cfg HubConfig, sfuEngine *sfu.Engine, ingestSrv *ingest.Server) *Hub {
	return &Hub{
		cfg:    cfg,
		sfu:    sfuEngine,
		ingest: ingestSrv,
		peers:  make(map[string]*peerConn),
		rooms:  make(map[string]*room),
	}
}

// DiscoveryBeacons builds beacons for all active rooms so LAN peers auto-discover hosted rooms.
func (h *Hub) DiscoveryBeacons() []protocol.DiscoveryBeacon {
	h.mu.RLock()
	defer h.mu.RUnlock()

	beacons := make([]protocol.DiscoveryBeacon, 0, len(h.rooms))
	for _, r := range h.rooms {
		hostName := "AstraHost"
		if hostPeer, ok := r.members[r.hostPeerID]; ok && hostPeer.displayName != "" {
			hostName = hostPeer.displayName
		}
		liveStreams := 0
		for _, st := range r.streams {
			if !st.pending {
				liveStreams++
			}
		}
		beacons = append(beacons, protocol.DiscoveryBeacon{
			RoomCode:       r.code,
			RoomName:       r.name,
			HostName:       hostName,
			HasPassword:    r.password != "",
			AstroDxDuel:    r.astrodxDuel,
			MemberCount:    len(r.members),
			StreamingCount: liveStreams,
		})
	}
	return beacons
}

// HandleWS upgrades HTTP connections to WebSocket and starts read/write pumps.
func (h *Hub) HandleWS(w http.ResponseWriter, r *http.Request) {
	ws, err := upgrader.Upgrade(w, r, nil)
	if err != nil {
		log.Printf("[hub] ws upgrade error: %v", err)
		return
	}

	peer := &peerConn{
		id:     "peer_" + randomHex(6),
		ws:     ws,
		sendCh: make(chan []byte, 128),
	}

	h.mu.Lock()
	h.peers[peer.id] = peer
	h.mu.Unlock()

	go h.writePump(peer)

	peer.sendJSON("welcome", "", protocol.WelcomePayload{
		PeerID:     peer.id,
		ServerMode: h.cfg.ServerMode,
		Version:    Version,
		IceServers: h.cfg.IceServers,
		LocalIPs:   discovery.LocalIPv4List(),
		Port:       h.cfg.Port,
	})

	h.readPump(peer)
}

// HandleInfo returns lightweight JSON metadata for latency probes and discovery verification.
func (h *Hub) HandleInfo(w http.ResponseWriter, _ *http.Request) {
	h.mu.RLock()
	roomCount := len(h.rooms)
	peerCount := len(h.peers)
	h.mu.RUnlock()

	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(map[string]any{
		"service":    "astracast-core",
		"version":    Version,
		"serverMode": h.cfg.ServerMode,
		"rooms":      roomCount,
		"peers":      peerCount,
		"localIps":   discovery.LocalIPv4List(),
		"port":       h.cfg.Port,
		"serverTsMs": time.Now().UnixMilli(),
	})
}

func (h *Hub) writePump(p *peerConn) {
	ticker := time.NewTicker(pingPeriod)
	defer func() {
		ticker.Stop()
		_ = p.ws.Close()
	}()

	for {
		select {
		case msg, ok := <-p.sendCh:
			_ = p.ws.SetWriteDeadline(time.Now().Add(writeWait))
			if !ok {
				_ = p.ws.WriteMessage(websocket.CloseMessage, nil)
				return
			}
			if err := p.ws.WriteMessage(websocket.TextMessage, msg); err != nil {
				return
			}
		case <-ticker.C:
			_ = p.ws.SetWriteDeadline(time.Now().Add(writeWait))
			if err := p.ws.WriteMessage(websocket.PingMessage, nil); err != nil {
				return
			}
		}
	}
}

func (h *Hub) readPump(p *peerConn) {
	defer func() {
		h.onPeerDisconnected(p)
		p.close()
	}()

	p.ws.SetReadLimit(512 * 1024)
	_ = p.ws.SetReadDeadline(time.Now().Add(pongWait))
	p.ws.SetPongHandler(func(string) error {
		return p.ws.SetReadDeadline(time.Now().Add(pongWait))
	})

	for {
		_, data, err := p.ws.ReadMessage()
		if err != nil {
			return
		}
		var env protocol.Envelope
		if err := json.Unmarshal(data, &env); err != nil {
			p.sendJSON("error", "", protocol.ErrorPayload{Code: "bad_json", Message: "Invalid JSON envelope"})
			continue
		}
		h.dispatch(p, env)
	}
}

func (h *Hub) dispatch(p *peerConn, env protocol.Envelope) {
	switch env.Type {
	case "ping":
		var req protocol.PingPayload
		_ = json.Unmarshal(env.Payload, &req)
		req.ServerTsMs = time.Now().UnixMilli()
		p.sendJSON("pong", env.RequestID, req)
	case "room.create":
		h.handleRoomCreate(p, env.RequestID, env.Payload)
	case "room.join":
		h.handleRoomJoin(p, env.RequestID, env.Payload)
	case "room.join_or_create":
		h.handleRoomJoinOrCreate(p, env.RequestID, env.Payload)
	case "room.leave":
		h.leaveCurrentRoom(p, false)
		p.sendJSON("room.left", env.RequestID, map[string]any{"ok": true})
	case "stream.publish.start":
		h.handlePublishStart(p, env.RequestID, env.Payload)
	case "stream.publish.stop":
		h.handlePublishStop(p, env.RequestID, env.Payload)
	case "stream.subscribe":
		h.handleStreamSubscribe(p, env.RequestID, env.Payload)
	case "stream.unsubscribe":
		h.handleStreamUnsubscribe(p, env.RequestID, env.Payload)
	case "stream.keyframe":
		h.handleKeyframe(p, env.Payload)
	case "stream.sync.set":
		h.handleStreamSyncSet(p, env.RequestID, env.Payload)
	case "duel.update":
		h.handleDuelUpdate(p, env.RequestID, env.Payload)
	case "duel.reset":
		h.handleDuelReset(p, env.RequestID, env.Payload)
	case "duel.command":
		h.handleDuelCommand(p, env.RequestID, env.Payload)
	case "duel.notice":
		h.handleDuelNotice(p, env.RequestID, env.Payload)
	case "webrtc.offer":
		h.handleWebRTCOffer(p, env.RequestID, env.Payload)
	case "webrtc.answer":
		h.handleWebRTCAnswer(p, env.RequestID, env.Payload)
	case "webrtc.ice":
		h.handleWebRTCICE(p, env.Payload)
	case "chat.send":
		h.handleChatSend(p, env.RequestID, env.Payload)
	default:
		p.sendJSON("error", env.RequestID, protocol.ErrorPayload{
			Code:    "unknown_type",
			Message: fmt.Sprintf("Unsupported message type: %s", env.Type),
		})
	}
}

func (h *Hub) handleRoomCreate(p *peerConn, reqID string, raw json.RawMessage) {
	var req protocol.RoomCreateRequest
	if err := json.Unmarshal(raw, &req); err != nil {
		p.sendJSON("error", reqID, protocol.ErrorPayload{Code: "bad_payload", Message: "Invalid room.create payload"})
		return
	}
	h.leaveCurrentRoom(p, false)

	if strings.TrimSpace(req.RoomName) == "" {
		req.RoomName = "星穹观测站"
	}
	if strings.TrimSpace(req.DisplayName) == "" {
		req.DisplayName = "星航员"
	}
	if req.Platform == "" {
		req.Platform = "windows"
	}

	h.mu.Lock()
	code := h.resolvePreferredOrRandomCodeLocked(req.PreferredCode)
	var duelState *protocol.DuelState
	if req.AstroDxDuel {
		duelState = newDefaultDuelState()
	}
	r := &room{
		id:          "rm_" + randomHex(6),
		code:        code,
		name:        strings.TrimSpace(req.RoomName),
		password:    req.Password,
		hostPeerID:  p.id,
		astrodxDuel: req.AstroDxDuel,
		members:     map[string]*peerConn{p.id: p},
		joinedAt:    map[string]int64{p.id: time.Now().UnixMilli()},
		streams:     make(map[string]*activeStream),
		duel:        duelState,
	}
	p.displayName = strings.TrimSpace(req.DisplayName)
	p.platform = req.Platform
	p.roomCode = code
	h.rooms[code] = r
	snap := r.snapshot()
	h.mu.Unlock()

	log.Printf("[hub] room created: code=%s name=%q host=%s (%s)", code, r.name, p.displayName, p.platform)
	p.sendJSON("room.state", reqID, snap)
}

func (h *Hub) handleRoomJoin(p *peerConn, reqID string, raw json.RawMessage) {
	var req protocol.RoomJoinRequest
	if err := json.Unmarshal(raw, &req); err != nil {
		p.sendJSON("error", reqID, protocol.ErrorPayload{Code: "bad_payload", Message: "Invalid room.join payload"})
		return
	}
	code := strings.ToUpper(strings.TrimSpace(req.RoomCode))
	h.leaveCurrentRoom(p, false)

	h.mu.Lock()
	r, ok := h.rooms[code]
	if !ok {
		h.mu.Unlock()
		p.sendJSON("error", reqID, protocol.ErrorPayload{Code: "room_not_found", Message: "未找到对应星域邀请码"})
		return
	}
	if r.password != "" && r.password != req.Password {
		h.mu.Unlock()
		p.sendJSON("error", reqID, protocol.ErrorPayload{Code: "wrong_password", Message: "星域访问密钥错误"})
		return
	}
	if strings.TrimSpace(req.DisplayName) == "" {
		req.DisplayName = "星际访客"
	}
	if req.Platform == "" {
		req.Platform = "android"
	}

	p.displayName = strings.TrimSpace(req.DisplayName)
	p.platform = req.Platform
	p.roomCode = code
	r.members[p.id] = p
	r.joinedAt[p.id] = time.Now().UnixMilli()
	snap := r.snapshot()
	others := make([]*peerConn, 0, len(r.members)-1)
	for id, m := range r.members {
		if id != p.id {
			others = append(others, m)
		}
	}
	h.mu.Unlock()

	p.sendJSON("room.state", reqID, snap)
	for _, m := range others {
		m.sendJSON("room.state", "", snap)
	}
	log.Printf("[hub] peer %s (%s/%s) joined room %s", p.id, p.displayName, p.platform, code)
}

func (h *Hub) handleRoomJoinOrCreate(p *peerConn, reqID string, raw json.RawMessage) {
	var req protocol.RoomJoinRequest
	if err := json.Unmarshal(raw, &req); err != nil {
		p.sendJSON("error", reqID, protocol.ErrorPayload{Code: "bad_payload", Message: "Invalid room.join_or_create payload"})
		return
	}
	code := sanitizeRoomCode(req.RoomCode)
	if code == "" {
		p.sendJSON("error", reqID, protocol.ErrorPayload{Code: "bad_payload", Message: "RoomCode is required"})
		return
	}
	h.leaveCurrentRoom(p, false)

	if strings.TrimSpace(req.DisplayName) == "" {
		req.DisplayName = "KOA 导播端"
	}
	if req.Platform == "" {
		req.Platform = "web"
	}

	h.mu.Lock()
	r, ok := h.rooms[code]
	var others []*peerConn
	if !ok {
		var duelState *protocol.DuelState
		if req.AstroDxDuel {
			duelState = newDefaultDuelState()
		}
		r = &room{
			id:          "rm_" + randomHex(6),
			code:        code,
			name:        "KOA 3rd 比赛房 " + code,
			password:    req.Password,
			hostPeerID:  p.id,
			astrodxDuel: req.AstroDxDuel,
			members:     map[string]*peerConn{p.id: p},
			joinedAt:    map[string]int64{p.id: time.Now().UnixMilli()},
			streams:     make(map[string]*activeStream),
			duel:        duelState,
		}
		h.rooms[code] = r
		log.Printf("[hub] room auto-created via join_or_create: code=%s host=%s (%s)", code, req.DisplayName, req.Platform)
	} else {
		if r.password != "" && r.password != req.Password {
			h.mu.Unlock()
			p.sendJSON("error", reqID, protocol.ErrorPayload{Code: "wrong_password", Message: "星域访问密钥错误"})
			return
		}
		r.members[p.id] = p
		r.joinedAt[p.id] = time.Now().UnixMilli()
		for id, m := range r.members {
			if id != p.id {
				others = append(others, m)
			}
		}
	}
	p.displayName = strings.TrimSpace(req.DisplayName)
	p.platform = req.Platform
	p.roomCode = code
	snap := r.snapshot()
	h.mu.Unlock()

	p.sendJSON("room.state", reqID, snap)
	for _, m := range others {
		m.sendJSON("room.state", "", snap)
	}
}

func (h *Hub) handlePublishStart(p *peerConn, reqID string, raw json.RawMessage) {
	var req protocol.PublishStartRequest
	if err := json.Unmarshal(raw, &req); err != nil {
		p.sendJSON("error", reqID, protocol.ErrorPayload{Code: "bad_payload", Message: "Invalid publish payload"})
		return
	}

	mode := req.Mode
	if mode == "" {
		mode = "webrtc"
	}
	if mode == "native_ingest" && h.ingest == nil {
		p.sendJSON("error", reqID, protocol.ErrorPayload{Code: "ingest_unavailable", Message: "当前服务器未开启本地原生硬件直推通道"})
		return
	}

	h.mu.Lock()
	roomCode := p.roomCode
	r, ok := h.rooms[roomCode]
	if !ok {
		h.mu.Unlock()
		p.sendJSON("error", reqID, protocol.ErrorPayload{Code: "not_in_room", Message: "请先进入星域房间再发起屏幕共享"})
		return
	}

	// Stop any previous stream published by the same peer to keep 1 active share per device cleanly.
	var staleStreams []*activeStream
	for sid, st := range r.streams {
		if st.info.PublisherID == p.id {
			staleStreams = append(staleStreams, st)
			delete(r.streams, sid)
		}
	}
	h.mu.Unlock()

	for _, st := range staleStreams {
		h.cleanupStream(st)
	}

	streamID := "st_" + randomHex(6)
	if req.Width <= 0 {
		req.Width = 1920
	}
	if req.Height <= 0 {
		req.Height = 1080
	}
	if req.FPS <= 0 {
		req.FPS = 60
	}
	if req.MaxBitrateKbps <= 0 {
		req.MaxBitrateKbps = 10000
	}
	if req.Codec == "" {
		req.Codec = "H264"
	}
	if req.SourceType == "" {
		req.SourceType = "screen"
	}
	if strings.TrimSpace(req.Title) == "" {
		req.Title = fmt.Sprintf("%s 的屏幕", p.displayName)
	}

	var ingestSess *ingest.Session
	var ingestToken string
	var ingestAddr string
	var ingestPort int

	sfuStream, err := h.sfu.CreateStream(
		streamID,
		mode,
		req.Codec,
		func() {
			if ingestSess != nil {
				ingestSess.RequestKeyframe()
			}
			p.sendJSON("stream.request_keyframe", "", protocol.StreamKeyframeRequest{StreamID: streamID})
		},
		func(count int) {
			h.updateViewerCount(roomCode, streamID, count)
		},
	)
	if err != nil {
		p.sendJSON("error", reqID, protocol.ErrorPayload{Code: "sfu_error", Message: err.Error()})
		return
	}
	sfuStream.SetAudioReadyCallback(func(mime string) {
		h.updateStreamAudio(roomCode, streamID, mime)
	})
	if mode == "native_ingest" && req.HasAudio {
		if err := sfuStream.EnableNativeAudio(); err != nil {
			log.Printf("[hub] stream %s EnableNativeAudio warning: %v", streamID, err)
		} else if req.AudioCodec == "" {
			req.AudioCodec = "audio/opus"
		}
	}
	// Pre-arm zero-copy compressed delay ring buffer for AstroDX Duel rooms so auto-sync works instantaneously.
	h.mu.RLock()
	isDuelRoom := r != nil && r.astrodxDuel
	h.mu.RUnlock()
	if isDuelRoom {
		sfuStream.EnableSyncBuffering()
	}

	if mode == "native_ingest" {
		ingestToken = randomHex(16)
		ingestAddr = h.ingest.LocalAddr()
		ingestPort = h.ingest.Port()
		tokCopy := ingestToken
		ingestSess = &ingest.Session{
			StreamID: streamID,
			Token:    ingestToken,
			OnConnect: func() {
				h.onNativeIngestConnected(roomCode, streamID, tokCopy, p)
			},
			OnFrame: func(frame ingest.EncodedFrame) {
				sfuStream.WriteNativeFrame(frame)
			},
			OnClose: func() {
				h.onNativeIngestClosed(roomCode, streamID, tokCopy, p)
			},
		}
		sfuStream.SetBitrateCallback(func(kbps uint32) {
			ingestSess.SuggestBitrateKbps(kbps)
		})
		h.ingest.Register(ingestSess)
	}

	info := protocol.StreamInfo{
		StreamID:       streamID,
		PublisherID:    p.id,
		PublisherName:  p.displayName,
		PublisherPlat:  p.platform,
		Title:          req.Title,
		SourceType:     req.SourceType,
		Width:          req.Width,
		Height:         req.Height,
		FPS:            req.FPS,
		MaxBitrateKbps: req.MaxBitrateKbps,
		Codec:          strings.ToUpper(req.Codec),
		EncoderName:    req.EncoderName,
		Mode:           mode,
		HasAudio:       req.HasAudio,
		AudioCodec:     req.AudioCodec,
		ViewerCount:    0,
	}

	waitForIngest := mode == "native_ingest" && req.WaitForIngest

	h.mu.Lock()
	r, ok = h.rooms[roomCode]
	if !ok {
		h.mu.Unlock()
		h.sfu.RemoveStream(streamID)
		if ingestToken != "" && h.ingest != nil {
			h.ingest.Unregister(ingestToken)
		}
		return
	}
	r.streams[streamID] = &activeStream{
		info:               info,
		ingestToken:        ingestToken,
		ingestSess:         ingestSess,
		pending:            waitForIngest,
		detachOnDisconnect: req.DetachOnDisconnect,
	}
	snap := r.snapshot()
	members := snapshotPeers(r)
	h.mu.Unlock()

	p.sendJSON("stream.publish.ready", reqID, protocol.PublishReadyPayload{
		Stream:      info,
		IngestAddr:  ingestAddr,
		IngestPort:  ingestPort,
		IngestToken: ingestToken,
	})
	if waitForIngest {
		tokCopy := ingestToken
		time.AfterFunc(90*time.Second, func() {
			h.expirePendingIngest(roomCode, streamID, tokCopy)
		})
		log.Printf("[hub] stream armed (waiting for ingest): id=%s port=%d %dx%d@%dfps by %s",
			streamID, ingestPort, info.Width, info.Height, info.FPS, p.displayName)
	} else {
		for _, m := range members {
			m.sendJSON("room.state", "", snap)
		}
		log.Printf("[hub] stream started: id=%s mode=%s %dx%d@%dfps by %s",
			streamID, mode, info.Width, info.Height, info.FPS, p.displayName)
	}
}

func (h *Hub) handlePublishStop(p *peerConn, reqID string, raw json.RawMessage) {
	var req protocol.PublishStopRequest
	if err := json.Unmarshal(raw, &req); err != nil {
		return
	}

	h.mu.Lock()
	r, ok := h.rooms[p.roomCode]
	if !ok {
		h.mu.Unlock()
		return
	}
	st, exists := r.streams[req.StreamID]
	if !exists || (st.info.PublisherID != p.id && r.hostPeerID != p.id) {
		h.mu.Unlock()
		return
	}
	delete(r.streams, req.StreamID)
	snap := r.snapshot()
	members := snapshotPeers(r)
	h.mu.Unlock()

	h.cleanupStream(st)
	p.sendJSON("stream.publish.stopped", reqID, map[string]any{"streamId": req.StreamID})
	for _, m := range members {
		m.sendJSON("room.state", "", snap)
	}
}

func (h *Hub) handleStreamSubscribe(p *peerConn, reqID string, raw json.RawMessage) {
	var req protocol.StreamSubscribeRequest
	if err := json.Unmarshal(raw, &req); err != nil {
		p.sendJSON("error", reqID, protocol.ErrorPayload{Code: "bad_payload", Message: "Invalid subscribe payload"})
		return
	}

	offerSDP, err := h.sfu.CreateSubscriberOfferWithSync(req.StreamID, p.id, req.Synced, func(cand protocol.ICECandidateInit) {
		p.sendJSON("webrtc.ice", "", protocol.WebRTCICEPayload{
			Role:      "subscribe",
			StreamID:  req.StreamID,
			Candidate: cand,
		})
	})
	if err != nil {
		p.sendJSON("error", reqID, protocol.ErrorPayload{Code: "subscribe_failed", Message: err.Error()})
		return
	}

	p.sendJSON("webrtc.offer", reqID, protocol.WebRTCSDPPayload{
		Role:     "subscribe",
		StreamID: req.StreamID,
		Type:     "offer",
		SDP:      offerSDP,
	})
}

func (h *Hub) handleStreamUnsubscribe(p *peerConn, reqID string, raw json.RawMessage) {
	var req protocol.StreamSubscribeRequest
	if err := json.Unmarshal(raw, &req); err != nil {
		return
	}
	if st, ok := h.sfu.GetStream(req.StreamID); ok {
		st.RemoveSubscriber(p.id)
	}
	p.sendJSON("stream.unsubscribed", reqID, map[string]any{"streamId": req.StreamID})
}

func (h *Hub) handleKeyframe(_ *peerConn, raw json.RawMessage) {
	var req protocol.StreamKeyframeRequest
	if err := json.Unmarshal(raw, &req); err != nil {
		return
	}
	if st, ok := h.sfu.GetStream(req.StreamID); ok {
		st.RequestKeyframe()
	}
}

func (h *Hub) handleStreamSyncSet(p *peerConn, reqID string, raw json.RawMessage) {
	var req protocol.StreamSyncDelaysRequest
	if err := json.Unmarshal(raw, &req); err != nil {
		p.sendJSON("error", reqID, protocol.ErrorPayload{Code: "bad_payload", Message: "Invalid stream.sync.set payload"})
		return
	}

	h.mu.Lock()
	r, ok := h.rooms[p.roomCode]
	if !ok {
		h.mu.Unlock()
		p.sendJSON("error", reqID, protocol.ErrorPayload{Code: "not_in_room", Message: "请先加入房间"})
		return
	}
	applied := make(map[string]int, len(req.DelaysMs))
	for sid, ms := range req.DelaysMs {
		st, exists := r.streams[sid]
		if !exists {
			continue
		}
		clamped, err := h.sfu.SetStreamSyncDelay(sid, ms)
		if err != nil {
			continue
		}
		st.info.SyncDelayMs = clamped
		applied[sid] = clamped
		if r.duel != nil {
			if r.duel.StreamDelaysMs == nil {
				r.duel.StreamDelaysMs = make(map[string]int)
			}
			r.duel.StreamDelaysMs[sid] = clamped
			r.duel.UpdatedAtMs = time.Now().UnixMilli()
		}
	}
	snap := r.snapshot()
	var duelSnap *protocol.DuelState
	if r.duel != nil {
		duelSnap = cloneDuelState(r.duel)
	}
	members := snapshotPeers(r)
	h.mu.Unlock()

	if reqID != "" {
		p.sendJSON("stream.sync.ack", reqID, map[string]any{"delaysMs": applied})
	}
	for _, m := range members {
		m.sendJSON("room.state", "", snap)
		if duelSnap != nil {
			m.sendJSON("duel.state", "", duelSnap)
		}
	}
	log.Printf("[hub] stream sync delays updated in room %s: %v", snap.RoomCode, applied)
}

func (h *Hub) handleDuelUpdate(p *peerConn, reqID string, raw json.RawMessage) {
	var req protocol.DuelUpdateRequest
	if err := json.Unmarshal(raw, &req); err != nil {
		p.sendJSON("error", reqID, protocol.ErrorPayload{Code: "bad_payload", Message: "Invalid duel.update payload"})
		return
	}

	h.mu.Lock()
	r, ok := h.rooms[p.roomCode]
	if !ok {
		h.mu.Unlock()
		p.sendJSON("error", reqID, protocol.ErrorPayload{Code: "not_in_room", Message: "请先加入房间"})
		return
	}
	if r.duel == nil {
		r.duel = newDefaultDuelState()
	}
	d := r.duel
	now := time.Now().UnixMilli()

	if req.Phase != nil {
		ph := strings.ToUpper(strings.TrimSpace(*req.Phase))
		if ph == "GAMEPLAY" || ph == "RESULTS" {
			d.Phase = ph
			if ph == "GAMEPLAY" && req.ResultsUntilMs == nil {
				d.ResultsUntilMs = 0
			}
		}
	}
	if req.ResultsUntilMs != nil {
		d.ResultsUntilMs = *req.ResultsUntilMs
	}
	if req.ClearSong {
		d.Song = nil
	} else if req.Song != nil {
		s := *req.Song
		if s.UpdatedAtMs == 0 {
			s.UpdatedAtMs = now
		}
		d.Song = &s
	}
	if req.ClearLivePlayers {
		d.LivePlayers = make(map[string]protocol.DuelPlayerLive)
	}
	if req.LivePlayers != nil {
		if d.LivePlayers == nil {
			d.LivePlayers = make(map[string]protocol.DuelPlayerLive)
		}
		for sid, lp := range req.LivePlayers {
			if lp.StreamID == "" {
				lp.StreamID = sid
			}
			if lp.UpdatedAtMs == 0 {
				lp.UpdatedAtMs = now
			}
			d.LivePlayers[sid] = lp
		}
	}
	if req.ClearResults {
		d.Results = make(map[string]protocol.DuelPlayerResult)
	}
	if req.Results != nil {
		if d.Results == nil {
			d.Results = make(map[string]protocol.DuelPlayerResult)
		}
		for sid, res := range req.Results {
			if res.StreamID == "" {
				res.StreamID = sid
			}
			if res.UpdatedAtMs == 0 {
				res.UpdatedAtMs = now
			}
			d.Results[sid] = res
		}
	}
	if req.SyncEnabled != nil {
		d.SyncEnabled = *req.SyncEnabled
	}
	if req.AudioFocusID != nil {
		d.AudioFocusID = *req.AudioFocusID
	}
	if req.AudioMode != nil {
		mode := strings.ToUpper(strings.TrimSpace(*req.AudioMode))
		if mode == "SINGLE_FOCUS" || mode == "MIX_SYNC" {
			d.AudioMode = mode
		}
	}
	if req.HostRendererOn != nil {
		d.HostRendererOn = *req.HostRendererOn
		if *req.HostRendererOn {
			d.HostRendererPeerID = p.id
		} else if d.HostRendererPeerID == p.id {
			d.HostRendererPeerID = ""
		}
	}
	delaysChanged := false
	if req.StreamDelaysMs != nil {
		if d.StreamDelaysMs == nil {
			d.StreamDelaysMs = make(map[string]int)
		}
		for sid, ms := range req.StreamDelaysMs {
			if st, exists := r.streams[sid]; exists {
				if clamped, err := h.sfu.SetStreamSyncDelay(sid, ms); err == nil {
					st.info.SyncDelayMs = clamped
					d.StreamDelaysMs[sid] = clamped
					delaysChanged = true
				}
			}
		}
	}
	d.UpdatedAtMs = now
	duelSnap := cloneDuelState(d)
	var roomSnap protocol.RoomSnapshot
	if delaysChanged {
		roomSnap = r.snapshot()
	}
	members := snapshotPeers(r)
	h.mu.Unlock()

	if reqID != "" {
		p.sendJSON("duel.state", reqID, duelSnap)
	}
	for _, m := range members {
		m.sendJSON("duel.state", "", duelSnap)
		if delaysChanged {
			m.sendJSON("room.state", "", roomSnap)
		}
	}
}

func (h *Hub) handleDuelReset(p *peerConn, reqID string, raw json.RawMessage) {
	var req protocol.DuelResetRequest
	_ = json.Unmarshal(raw, &req)

	h.mu.Lock()
	r, ok := h.rooms[p.roomCode]
	if !ok {
		h.mu.Unlock()
		return
	}
	if r.duel == nil {
		r.duel = newDefaultDuelState()
	}
	r.duel.RoundNumber++
	r.duel.Phase = "GAMEPLAY"
	r.duel.ResultsUntilMs = 0
	r.duel.LivePlayers = make(map[string]protocol.DuelPlayerLive)
	r.duel.Results = make(map[string]protocol.DuelPlayerResult)
	r.duel.StreamDelaysMs = make(map[string]int)
	if req.ClearSong {
		r.duel.Song = nil
	}
	r.duel.UpdatedAtMs = time.Now().UnixMilli()

	for sid, st := range r.streams {
		_, _ = h.sfu.SetStreamSyncDelay(sid, 0)
		st.info.SyncDelayMs = 0
	}
	duelSnap := cloneDuelState(r.duel)
	roomSnap := r.snapshot()
	members := snapshotPeers(r)
	h.mu.Unlock()

	if reqID != "" {
		p.sendJSON("duel.state", reqID, duelSnap)
	}
	for _, m := range members {
		m.sendJSON("duel.state", "", duelSnap)
		m.sendJSON("room.state", "", roomSnap)
	}
}

func (h *Hub) handleDuelCommand(p *peerConn, reqID string, raw json.RawMessage) {
	var req protocol.DuelCommandRequest
	if err := json.Unmarshal(raw, &req); err != nil {
		return
	}
	action := strings.TrimSpace(req.Action)
	if action == "" {
		return
	}
	h.mu.RLock()
	r, ok := h.rooms[p.roomCode]
	if !ok {
		h.mu.RUnlock()
		return
	}
	members := snapshotPeers(r)
	h.mu.RUnlock()

	payload := map[string]any{
		"action":     action,
		"fromPeerId": p.id,
		"tsMs":       time.Now().UnixMilli(),
	}
	for _, m := range members {
		m.sendJSON("duel.command", "", payload)
	}
	if reqID != "" {
		p.sendJSON("duel.command.ack", reqID, map[string]any{"ok": true, "action": action})
	}
}

func (h *Hub) handleDuelNotice(p *peerConn, reqID string, raw json.RawMessage) {
	var req protocol.DuelNoticePayload
	if err := json.Unmarshal(raw, &req); err != nil {
		p.sendJSON("error", reqID, protocol.ErrorPayload{Code: "bad_payload", Message: "Invalid duel.notice payload"})
		return
	}
	req.Stage = strings.ToUpper(strings.TrimSpace(req.Stage))
	req.Title = strings.TrimSpace(req.Title)
	req.Body = strings.TrimSpace(req.Body)
	req.TargetPeerID = strings.TrimSpace(req.TargetPeerID)
	req.TargetStreamID = strings.TrimSpace(req.TargetStreamID)
	if req.Title == "" && req.Body == "" {
		return
	}
	if req.TimestampMs == 0 {
		req.TimestampMs = time.Now().UnixMilli()
	}
	if strings.TrimSpace(req.NoticeID) == "" {
		req.NoticeID = "ntc_" + randomHex(6)
	}

	h.mu.Lock()
	roomCode := p.roomCode
	r, ok := h.rooms[roomCode]
	if !ok {
		h.mu.Unlock()
		p.sendJSON("error", reqID, protocol.ErrorPayload{Code: "not_in_room", Message: "请先加入房间"})
		return
	}
	if req.RoundNumber == 0 && r.duel != nil {
		req.RoundNumber = r.duel.RoundNumber
	}

	excludedStreams := make(map[string]bool, len(req.ExcludeStreamIDs))
	excludedPeers := make(map[string]bool)
	for _, sid := range req.ExcludeStreamIDs {
		sid = strings.TrimSpace(sid)
		if sid == "" {
			continue
		}
		excludedStreams[sid] = true
		if st, exists := r.streams[sid]; exists {
			excludedPeers[st.info.PublisherID] = true
		}
	}

	playingPeers := make(map[string]bool)
	if r.duel != nil {
		for sid, lp := range r.duel.LivePlayers {
			if strings.ToUpper(strings.TrimSpace(lp.ScreenState)) == "PLAYING" {
				if st, exists := r.streams[sid]; exists {
					playingPeers[st.info.PublisherID] = true
				}
			}
		}
	}

	hasExplicitTarget := req.TargetPeerID != "" || req.TargetStreamID != ""
	var wsTargets []*peerConn
	var ingestTargets []*ingest.Session
	seenSess := make(map[*ingest.Session]bool)

	addIngestIfMobile := func(st *activeStream) {
		if st == nil || st.ingestSess == nil || !st.ingestSess.IsConnected() {
			return
		}
		plat := strings.ToLower(st.info.PublisherPlat)
		if plat != "ios" && plat != "android" {
			return
		}
		if seenSess[st.ingestSess] {
			return
		}
		seenSess[st.ingestSess] = true
		ingestTargets = append(ingestTargets, st.ingestSess)
	}

	if !req.ChatOnly {
		if hasExplicitTarget {
			targetPeerID := req.TargetPeerID
			if req.TargetStreamID != "" {
				if st, exists := r.streams[req.TargetStreamID]; exists {
					if targetPeerID == "" {
						targetPeerID = st.info.PublisherID
					}
					addIngestIfMobile(st)
				}
			}
			if targetPeerID != "" {
				if m, exists := r.members[targetPeerID]; exists {
					wsTargets = append(wsTargets, m)
				}
				for _, st := range r.streams {
					if st.info.PublisherID == targetPeerID {
						addIngestIfMobile(st)
					}
				}
			}
		} else {
			skipPlaying := req.Stage != "STREAM_STALLED"
			for id, m := range r.members {
				if (skipPlaying && playingPeers[id]) || excludedPeers[id] {
					continue
				}
				wsTargets = append(wsTargets, m)
			}
			for sid, st := range r.streams {
				if (skipPlaying && playingPeers[st.info.PublisherID]) || excludedStreams[sid] || excludedPeers[st.info.PublisherID] {
					continue
				}
				addIngestIfMobile(st)
			}
		}
	}

	var chatMsg *protocol.ChatMessage
	var allMembers []*peerConn
	if req.AlsoChat || req.ChatOnly {
		chatText := req.Title
		if req.Title != "" && req.Body != "" {
			chatText = req.Title + " · " + req.Body
		} else if req.Body != "" {
			chatText = req.Body
		}
		if len([]rune(chatText)) > 400 {
			chatText = string([]rune(chatText)[:400])
		}
		msg := protocol.ChatMessage{
			ID:             "msg_" + randomHex(6),
			RoomCode:       roomCode,
			SenderPeerID:   p.id,
			SenderName:     "AstroDX 赛场播报",
			SenderPlatform: p.platform,
			IsSystem:       true,
			Side:           "SYSTEM",
			Text:           chatText,
			TimestampMs:    req.TimestampMs,
		}
		r.chatHistory = append(r.chatHistory, msg)
		if len(r.chatHistory) > 100 {
			r.chatHistory = r.chatHistory[len(r.chatHistory)-100:]
		}
		chatMsg = &msg
		allMembers = snapshotPeers(r)
	}
	h.mu.Unlock()

	for _, m := range wsTargets {
		m.sendJSON("duel.notice", "", req)
	}
	for _, sess := range ingestTargets {
		s := sess
		nid := req.NoticeID
		title := req.Title
		body := req.Body
		go func() {
			if err := s.SendNotice(nid, title, body); err != nil {
				log.Printf("[hub] mobile reverse notice failed on stream %s: %v", s.StreamID, err)
			}
		}()
	}
	if chatMsg != nil {
		for _, m := range allMembers {
			m.sendJSON("chat.message", "", *chatMsg)
		}
	}
	if reqID != "" {
		p.sendJSON("duel.notice.ack", reqID, map[string]any{
			"ok":            true,
			"noticeId":      req.NoticeID,
			"stage":         req.Stage,
			"wsTargets":     len(wsTargets),
			"nativeTargets": len(ingestTargets),
		})
	}
	log.Printf("[hub] duel.notice [%s] id=%s stage=%s chatOnly=%v targets(ws=%d,mobile=%d) title=%q",
		roomCode, req.NoticeID, req.Stage, req.ChatOnly, len(wsTargets), len(ingestTargets), req.Title)
}

func (h *Hub) handleWebRTCOffer(p *peerConn, reqID string, raw json.RawMessage) {
	var req protocol.WebRTCSDPPayload
	if err := json.Unmarshal(raw, &req); err != nil {
		return
	}
	if req.Role != "publish" {
		return
	}

	answerSDP, err := h.sfu.HandlePublisherOffer(req.StreamID, req.SDP, func(cand protocol.ICECandidateInit) {
		p.sendJSON("webrtc.ice", "", protocol.WebRTCICEPayload{
			Role:      "publish",
			StreamID:  req.StreamID,
			Candidate: cand,
		})
	})
	if err != nil {
		p.sendJSON("error", reqID, protocol.ErrorPayload{Code: "publish_offer_failed", Message: err.Error()})
		return
	}

	p.sendJSON("webrtc.answer", reqID, protocol.WebRTCSDPPayload{
		Role:     "publish",
		StreamID: req.StreamID,
		Type:     "answer",
		SDP:      answerSDP,
	})
}

func (h *Hub) handleWebRTCAnswer(p *peerConn, reqID string, raw json.RawMessage) {
	var req protocol.WebRTCSDPPayload
	if err := json.Unmarshal(raw, &req); err != nil {
		return
	}
	if req.Role != "subscribe" {
		return
	}
	if err := h.sfu.HandleSubscriberAnswer(req.StreamID, p.id, req.SDP); err != nil {
		p.sendJSON("error", reqID, protocol.ErrorPayload{Code: "subscribe_answer_failed", Message: err.Error()})
	}
}

func (h *Hub) handleWebRTCICE(p *peerConn, raw json.RawMessage) {
	var req protocol.WebRTCICEPayload
	if err := json.Unmarshal(raw, &req); err != nil {
		return
	}
	if req.Role == "publish" {
		_ = h.sfu.AddPublisherICE(req.StreamID, req.Candidate)
	} else if req.Role == "subscribe" {
		_ = h.sfu.AddSubscriberICE(req.StreamID, p.id, req.Candidate)
	}
}

func (h *Hub) handleChatSend(p *peerConn, reqID string, raw json.RawMessage) {
	var req protocol.ChatSendRequest
	if err := json.Unmarshal(raw, &req); err != nil {
		p.sendJSON("error", reqID, protocol.ErrorPayload{Code: "bad_payload", Message: "Invalid chat.send payload"})
		return
	}
	text := strings.TrimSpace(req.Text)
	if text == "" {
		return
	}
	if len([]rune(text)) > 400 {
		text = string([]rune(text)[:400])
	}

	h.mu.Lock()
	roomCode := p.roomCode
	r, ok := h.rooms[roomCode]
	if !ok {
		h.mu.Unlock()
		p.sendJSON("error", reqID, protocol.ErrorPayload{Code: "not_in_room", Message: "请先进入星域房间再发送聊天消息"})
		return
	}
	senderName := p.displayName
	if req.IsSystem && strings.TrimSpace(req.DisplayName) != "" {
		senderName = strings.TrimSpace(req.DisplayName)
	}
	if senderName == "" {
		senderName = "星航员"
	}

	msg := protocol.ChatMessage{
		ID:             "msg_" + randomHex(6),
		RoomCode:       roomCode,
		SenderPeerID:   p.id,
		SenderName:     senderName,
		SenderPlatform: p.platform,
		IsSystem:       req.IsSystem,
		Side:           strings.ToUpper(strings.TrimSpace(req.Side)),
		Text:           text,
		TimestampMs:    time.Now().UnixMilli(),
	}
	r.chatHistory = append(r.chatHistory, msg)
	if len(r.chatHistory) > 100 {
		r.chatHistory = r.chatHistory[len(r.chatHistory)-100:]
	}
	members := snapshotPeers(r)
	h.mu.Unlock()

	for _, m := range members {
		m.sendJSON("chat.message", "", msg)
	}
	if reqID != "" {
		p.sendJSON("chat.ack", reqID, msg)
	}
	log.Printf("[hub] chat [%s] %s: %s", roomCode, msg.SenderName, msg.Text)
}

func (h *Hub) updateViewerCount(roomCode, streamID string, count int) {
	h.mu.Lock()
	r, ok := h.rooms[roomCode]
	if !ok {
		h.mu.Unlock()
		return
	}
	st, exists := r.streams[streamID]
	if !exists {
		h.mu.Unlock()
		return
	}
	st.info.ViewerCount = count
	snap := r.snapshot()
	members := snapshotPeers(r)
	h.mu.Unlock()

	for _, m := range members {
		m.sendJSON("room.state", "", snap)
	}
}

func (h *Hub) updateStreamAudio(roomCode, streamID, mime string) {
	h.mu.Lock()
	r, ok := h.rooms[roomCode]
	if !ok {
		h.mu.Unlock()
		return
	}
	st, exists := r.streams[streamID]
	if !exists {
		h.mu.Unlock()
		return
	}
	st.info.HasAudio = true
	if mime != "" {
		st.info.AudioCodec = mime
	}
	snap := r.snapshot()
	members := snapshotPeers(r)
	h.mu.Unlock()

	for _, m := range members {
		m.sendJSON("room.state", "", snap)
	}
}

func (h *Hub) onNativeIngestConnected(roomCode, streamID, token string, pub *peerConn) {
	h.mu.Lock()
	r, ok := h.rooms[roomCode]
	if !ok {
		h.mu.Unlock()
		return
	}
	st, exists := r.streams[streamID]
	if !exists || st.ingestToken != token {
		h.mu.Unlock()
		return
	}
	wasPending := st.pending
	st.pending = false
	snap := r.snapshot()
	members := snapshotPeers(r)
	h.mu.Unlock()

	log.Printf("[hub] native ingest connected for stream %s (wasPending=%v)", streamID, wasPending)
	if pub != nil {
		pub.sendJSON("stream.ingest.connected", "", map[string]any{"streamId": streamID})
	}
	if wasPending {
		for _, m := range members {
			m.sendJSON("room.state", "", snap)
		}
	}
}

func (h *Hub) onNativeIngestClosed(roomCode, streamID, token string, pub *peerConn) {
	h.mu.Lock()
	r, ok := h.rooms[roomCode]
	if !ok {
		h.mu.Unlock()
		return
	}
	st, exists := r.streams[streamID]
	if !exists || st.ingestToken != token {
		h.mu.Unlock()
		return
	}
	delete(r.streams, streamID)
	var snap protocol.RoomSnapshot
	var members []*peerConn
	if len(r.members) == 0 && len(r.streams) == 0 {
		delete(h.rooms, roomCode)
	} else {
		snap = r.snapshot()
		members = snapshotPeers(r)
	}
	h.mu.Unlock()

	log.Printf("[hub] native ingest disconnected; cleaning up stream %s", streamID)
	h.cleanupStream(st)
	if pub != nil {
		pub.sendJSON("stream.publish.stopped", "", map[string]any{"streamId": streamID})
	}
	for _, m := range members {
		m.sendJSON("room.state", "", snap)
	}
}

func (h *Hub) expirePendingIngest(roomCode, streamID, token string) {
	h.mu.Lock()
	r, ok := h.rooms[roomCode]
	if !ok {
		h.mu.Unlock()
		return
	}
	st, exists := r.streams[streamID]
	if !exists || st.ingestToken != token || !st.pending {
		h.mu.Unlock()
		return
	}
	delete(r.streams, streamID)
	h.mu.Unlock()

	log.Printf("[hub] expired pending native ingest stream %s (no encoder connected within 90s)", streamID)
	h.cleanupStream(st)
}

func (h *Hub) leaveCurrentRoom(p *peerConn, isDisconnect bool) {
	h.mu.Lock()
	code := p.roomCode
	if code == "" {
		h.mu.Unlock()
		return
	}
	p.roomCode = ""
	r, ok := h.rooms[code]
	if !ok {
		h.mu.Unlock()
		return
	}

	delete(r.members, p.id)
	delete(r.joinedAt, p.id)

	// Collect streams published by this peer and also list all room streams to unsubscribe peer from.
	var removedStreams []*activeStream
	var remainingStreamIDs []string
	for sid, st := range r.streams {
		if st.info.PublisherID == p.id {
			// If iOS app WebSocket is suspended by OS while switching to a game, keep active ReplayKit stream alive!
			if isDisconnect && st.detachOnDisconnect && st.ingestSess != nil && st.ingestSess.IsConnected() {
				log.Printf("[hub] keeping detached native ingest stream %s alive after peer %s WS disconnect", sid, p.id)
				remainingStreamIDs = append(remainingStreamIDs, sid)
				continue
			}
			removedStreams = append(removedStreams, st)
			delete(r.streams, sid)
		} else {
			remainingStreamIDs = append(remainingStreamIDs, sid)
		}
	}

	// Release hostRendererOn if the peer acting as AI renderer left/disconnected so another renderer (e.g. OBS) can take over.
	rendererReleased := false
	if r.duel != nil && r.duel.HostRendererPeerID == p.id {
		r.duel.HostRendererOn = false
		r.duel.HostRendererPeerID = ""
		r.duel.UpdatedAtMs = time.Now().UnixMilli()
		rendererReleased = true
	}

	// Migrate host if room still has members; destroy room only when both members and detached streams are gone.
	var snap protocol.RoomSnapshot
	var duelSnap *protocol.DuelState
	var members []*peerConn
	if len(r.members) == 0 && len(r.streams) == 0 {
		delete(h.rooms, code)
	} else {
		if r.hostPeerID == p.id {
			for nextID := range r.members {
				r.hostPeerID = nextID
				break
			}
		}
		snap = r.snapshot()
		if rendererReleased && r.duel != nil {
			duelSnap = cloneDuelState(r.duel)
		}
		members = snapshotPeers(r)
	}
	h.mu.Unlock()

	for _, st := range removedStreams {
		h.cleanupStream(st)
	}
	for _, sid := range remainingStreamIDs {
		if sfuStream, exists := h.sfu.GetStream(sid); exists {
			sfuStream.RemoveSubscriber(p.id)
		}
	}
	for _, m := range members {
		m.sendJSON("room.state", "", snap)
		if duelSnap != nil {
			m.sendJSON("duel.state", "", duelSnap)
		}
	}
}

func (h *Hub) onPeerDisconnected(p *peerConn) {
	h.leaveCurrentRoom(p, true)
	h.mu.Lock()
	delete(h.peers, p.id)
	h.mu.Unlock()
}

func (h *Hub) cleanupStream(st *activeStream) {
	h.sfu.RemoveStream(st.info.StreamID)
	if st.ingestToken != "" && h.ingest != nil {
		h.ingest.Unregister(st.ingestToken)
	}
}

func (h *Hub) generateUniqueCodeLocked() string {
	for {
		b := make([]byte, 6)
		_, _ = rand.Read(b)
		var sb strings.Builder
		for _, v := range b {
			sb.WriteByte(codeChars[int(v)%len(codeChars)])
		}
		code := sb.String()
		if _, exists := h.rooms[code]; !exists {
			return code
		}
	}
}

func (h *Hub) resolvePreferredOrRandomCodeLocked(preferred string) string {
	cleaned := sanitizeRoomCode(preferred)
	if len(cleaned) >= 4 && len(cleaned) <= 12 {
		if _, exists := h.rooms[cleaned]; !exists {
			return cleaned
		}
	}
	return h.generateUniqueCodeLocked()
}

func sanitizeRoomCode(raw string) string {
	raw = strings.ToUpper(strings.TrimSpace(raw))
	var sb strings.Builder
	for _, r := range raw {
		if (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') {
			sb.WriteRune(r)
		}
	}
	return sb.String()
}

func snapshotPeers(r *room) []*peerConn {
	out := make([]*peerConn, 0, len(r.members))
	for _, m := range r.members {
		out = append(out, m)
	}
	return out
}

func randomHex(nBytes int) string {
	b := make([]byte, nBytes)
	_, _ = rand.Read(b)
	return hex.EncodeToString(b)
}
