package ingest

import (
	"bufio"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"sync"
	"time"
)

const (
	FrameMagic       uint32 = 0x41535452 // "ASTR"
	FrameHeaderSize         = 16
	MaxFrameSize            = 8 * 1024 * 1024 // 8 MB safety cap per frame
	MaxNoticeBytes          = 4096
	FlagKeyframe     uint8  = 1 << 0
	FlagCodecConfig  uint8  = 1 << 1
	FlagAudio        uint8  = 1 << 2
	CodecH264        uint8  = 0
	CodecHEVC        uint8  = 1
	CodecOpus        uint8  = 2
	CodecPCM16       uint8  = 3
	CtrlReqKeyframe  byte   = 'K'
	CtrlSetBitrate   byte   = 'B'
	CtrlNotice       byte   = 'N' // [CtrlNotice][uint16 LE len][utf8 json {"id","title","body"}]
	handshakeTimeout        = 10 * time.Second
)

// EncodedFrame represents one encoded video (Annex-B H.264/HEVC) or audio (Opus/PCM16) frame delivered from native hardware ingest.
type EncodedFrame struct {
	Data       []byte
	Duration   time.Duration
	IsKeyframe bool
	IsConfig   bool
	IsAudioFlag bool
	CodecID    uint8 // 0 = H264, 1 = HEVC, 2 = Opus, 3 = PCM16 LE 48kHz stereo
}

// IsAudio reports whether this frame carries audio data rather than video.
func (f EncodedFrame) IsAudio() bool {
	return f.IsAudioFlag || f.CodecID == CodecOpus || f.CodecID == CodecPCM16
}

// Session represents an authorized native hardware ingest connection for one stream.
type Session struct {
	StreamID  string
	Token     string
	OnConnect func()
	OnFrame   func(frame EncodedFrame)
	OnClose   func()

	mu      sync.Mutex
	writeMu sync.Mutex
	conn    net.Conn
}

// IsConnected reports whether an active ingest TCP client is currently attached.
func (s *Session) IsConnected() bool {
	s.mu.Lock()
	connected := s.conn != nil
	s.mu.Unlock()
	return connected
}

// RequestKeyframe sends a 1-byte 'K' command back to the native hardware encoder.
func (s *Session) RequestKeyframe() {
	s.mu.Lock()
	c := s.conn
	s.mu.Unlock()
	if c != nil {
		s.writeMu.Lock()
		_, _ = c.Write([]byte{CtrlReqKeyframe})
		s.writeMu.Unlock()
	}
}

// SuggestBitrateKbps sends a bitrate hint ('B' + uint32 LE kbps) to the native hardware encoder.
func (s *Session) SuggestBitrateKbps(kbps uint32) {
	s.mu.Lock()
	c := s.conn
	s.mu.Unlock()
	if c != nil {
		var buf [5]byte
		buf[0] = CtrlSetBitrate
		binary.LittleEndian.PutUint32(buf[1:5], kbps)
		s.writeMu.Lock()
		_, _ = c.Write(buf[:])
		s.writeMu.Unlock()
	}
}

// SendNotice sends a framed reverse notification ('N' + uint16 LE len + UTF-8 JSON {"id","title","body"})
// to iOS/Android native capture extensions so players see OS banners even while the Flutter app is backgrounded.
func (s *Session) SendNotice(id, title, body string) error {
	s.mu.Lock()
	c := s.conn
	s.mu.Unlock()
	if c == nil {
		return net.ErrClosed
	}

	type noticeWire struct {
		ID    string `json:"id,omitempty"`
		Title string `json:"title"`
		Body  string `json:"body"`
	}
	payload, err := json.Marshal(noticeWire{
		ID:    id,
		Title: title,
		Body:  body,
	})
	if err != nil {
		return err
	}
	if len(payload) > MaxNoticeBytes {
		runes := []rune(body)
		for len(payload) > MaxNoticeBytes && len(runes) > 0 {
			cut := len(runes) * 3 / 4
			if cut == len(runes) {
				cut--
			}
			runes = runes[:cut]
			payload, err = json.Marshal(noticeWire{
				ID:    id,
				Title: title,
				Body:  string(runes),
			})
			if err != nil {
				return err
			}
		}
		if len(payload) > MaxNoticeBytes {
			return fmt.Errorf("notice payload exceeds %d bytes", MaxNoticeBytes)
		}
	}

	frame := make([]byte, 3+len(payload))
	frame[0] = CtrlNotice
	binary.LittleEndian.PutUint16(frame[1:3], uint16(len(payload)))
	copy(frame[3:], payload)

	s.writeMu.Lock()
	defer s.writeMu.Unlock()
	_ = c.SetWriteDeadline(time.Now().Add(500 * time.Millisecond))
	defer func() { _ = c.SetWriteDeadline(time.Time{}) }()
	_, err = c.Write(frame)
	return err
}

// Close closes the underlying ingest socket if connected.
func (s *Session) Close() {
	s.mu.Lock()
	c := s.conn
	s.conn = nil
	s.mu.Unlock()
	if c != nil {
		_ = c.Close()
	}
}

// Server listens on TCP for zero-overhead native hardware encoder streams (Windows NVENC / iOS VideoToolbox).
type Server struct {
	listener net.Listener

	mu       sync.RWMutex
	sessions map[string]*Session // token -> session
}

// NewServer creates and binds a loopback TCP ingest listener (127.0.0.1:0).
func NewServer() (*Server, error) {
	return NewServerWithAddr("127.0.0.1:0")
}

// NewServerWithAddr creates and binds a TCP4 ingest listener on listenAddr (e.g. "0.0.0.0:7789").
func NewServerWithAddr(listenAddr string) (*Server, error) {
	ln, err := net.Listen("tcp4", listenAddr)
	if err != nil {
		return nil, fmt.Errorf("ingest listen %s: %w", listenAddr, err)
	}
	s := &Server{
		listener: ln,
		sessions: make(map[string]*Session),
	}
	go s.acceptLoop()
	return s, nil
}

// Addr returns the raw bound TCP listener address.
func (s *Server) Addr() string {
	return s.listener.Addr().String()
}

// Port returns the bound TCP port number.
func (s *Server) Port() int {
	if tcpAddr, ok := s.listener.Addr().(*net.TCPAddr); ok {
		return tcpAddr.Port
	}
	return 0
}

// LocalAddr returns a loopback dialable address (127.0.0.1:PORT) for local Windows encoders.
func (s *Server) LocalAddr() string {
	return fmt.Sprintf("127.0.0.1:%d", s.Port())
}

// Register authorizes a token for a stream ingest session.
func (s *Server) Register(sess *Session) {
	s.mu.Lock()
	s.sessions[sess.Token] = sess
	s.mu.Unlock()
}

// Unregister removes and closes a stream ingest session.
func (s *Server) Unregister(token string) {
	s.mu.Lock()
	sess, ok := s.sessions[token]
	if ok {
		delete(s.sessions, token)
	}
	s.mu.Unlock()
	if ok {
		sess.Close()
	}
}

// Close shuts down the ingest server and all active sessions.
func (s *Server) Close() error {
	s.mu.Lock()
	for k, sess := range s.sessions {
		sess.Close()
		delete(s.sessions, k)
	}
	s.mu.Unlock()
	return s.listener.Close()
}

func (s *Server) acceptLoop() {
	for {
		conn, err := s.listener.Accept()
		if err != nil {
			if !errors.Is(err, net.ErrClosed) {
				log.Printf("[ingest] accept error: %v", err)
			}
			return
		}
		if tcpConn, ok := conn.(*net.TCPConn); ok {
			_ = tcpConn.SetNoDelay(true)
			_ = tcpConn.SetReadBuffer(2 * 1024 * 1024)
			_ = tcpConn.SetKeepAlive(true)
			_ = tcpConn.SetKeepAlivePeriod(10 * time.Second)
		}
		go s.handleConn(conn)
	}
}

func (s *Server) handleConn(conn net.Conn) {
	defer conn.Close()

	// Handshake: [2 bytes uint16 LE token length][token bytes]
	_ = conn.SetReadDeadline(time.Now().Add(handshakeTimeout))
	var lenBuf [2]byte
	if _, err := io.ReadFull(conn, lenBuf[:]); err != nil {
		return
	}
	tokenLen := int(binary.LittleEndian.Uint16(lenBuf[:]))
	if tokenLen <= 0 || tokenLen > 128 {
		return
	}
	tokenBytes := make([]byte, tokenLen)
	if _, err := io.ReadFull(conn, tokenBytes); err != nil {
		return
	}
	token := string(tokenBytes)

	s.mu.RLock()
	sess, ok := s.sessions[token]
	s.mu.RUnlock()
	if !ok {
		log.Printf("[ingest] rejected unknown token")
		return
	}

	_ = conn.SetReadDeadline(time.Time{})
	sess.mu.Lock()
	if sess.conn != nil {
		_ = sess.conn.Close()
	}
	sess.conn = conn
	sess.mu.Unlock()

	if sess.OnConnect != nil {
		go sess.OnConnect()
	}

	defer func() {
		wasCurrent := false
		sess.mu.Lock()
		if sess.conn == conn {
			sess.conn = nil
			wasCurrent = true
		}
		sess.mu.Unlock()
		if wasCurrent && sess.OnClose != nil {
			sess.OnClose()
		}
	}()

	reader := bufio.NewReaderSize(conn, 512*1024)
	var hdr [FrameHeaderSize]byte
	for {
		if _, err := io.ReadFull(reader, hdr[:]); err != nil {
			if !errors.Is(err, io.EOF) && !errors.Is(err, net.ErrClosed) {
				log.Printf("[ingest] stream %s read header error: %v", sess.StreamID, err)
			}
			return
		}
		magic := binary.LittleEndian.Uint32(hdr[0:4])
		if magic != FrameMagic {
			log.Printf("[ingest] stream %s invalid frame magic 0x%x", sess.StreamID, magic)
			return
		}
		flags := hdr[4]
		codecID := hdr[5]
		payloadLen := binary.LittleEndian.Uint32(hdr[8:12])
		durationUs := binary.LittleEndian.Uint32(hdr[12:16])

		if payloadLen == 0 || payloadLen > MaxFrameSize {
			log.Printf("[ingest] stream %s invalid payload size %d", sess.StreamID, payloadLen)
			return
		}

		payload := make([]byte, payloadLen)
		if _, err := io.ReadFull(reader, payload); err != nil {
			if !errors.Is(err, io.EOF) && !errors.Is(err, net.ErrClosed) {
				log.Printf("[ingest] stream %s read payload error: %v", sess.StreamID, err)
			}
			return
		}

		dur := time.Duration(durationUs) * time.Microsecond
		if dur <= 0 {
			dur = time.Second / 60
		}

		if sess.OnFrame != nil {
			sess.OnFrame(EncodedFrame{
				Data:        payload,
				Duration:    dur,
				IsKeyframe:  (flags & FlagKeyframe) != 0,
				IsConfig:    (flags & FlagCodecConfig) != 0,
				IsAudioFlag: (flags & FlagAudio) != 0,
				CodecID:     codecID,
			})
		}
	}
}
