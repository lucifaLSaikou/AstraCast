package ingest

import (
	"bufio"
	"encoding/binary"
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
	FlagKeyframe     uint8  = 1 << 0
	FlagCodecConfig  uint8  = 1 << 1
	CtrlReqKeyframe  byte   = 'K'
	CtrlSetBitrate   byte   = 'B'
	handshakeTimeout        = 10 * time.Second
)

// EncodedFrame represents one Annex-B H.264/HEVC access unit delivered from native hardware encoder.
type EncodedFrame struct {
	Data       []byte
	Duration   time.Duration
	IsKeyframe bool
	IsConfig   bool
	CodecID    uint8 // 0 = H264, 1 = HEVC
}

// Session represents an authorized local native ingest connection for one stream.
type Session struct {
	StreamID string
	Token    string
	OnFrame  func(frame EncodedFrame)
	OnClose  func()

	mu   sync.Mutex
	conn net.Conn
}

// RequestKeyframe sends a 1-byte 'K' command back to the native C++ hardware encoder.
func (s *Session) RequestKeyframe() {
	s.mu.Lock()
	c := s.conn
	s.mu.Unlock()
	if c != nil {
		_, _ = c.Write([]byte{CtrlReqKeyframe})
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
		_, _ = c.Write(buf[:])
	}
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

// Server listens on loopback TCP (127.0.0.1:0) for zero-overhead native hardware encoder streams.
type Server struct {
	listener net.Listener

	mu       sync.RWMutex
	sessions map[string]*Session // token -> session
}

// NewServer creates and binds a loopback TCP ingest listener.
func NewServer() (*Server, error) {
	ln, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return nil, fmt.Errorf("ingest listen: %w", err)
	}
	s := &Server{
		listener: ln,
		sessions: make(map[string]*Session),
	}
	go s.acceptLoop()
	return s, nil
}

// Addr returns the bound loopback TCP address (127.0.0.1:PORT).
func (s *Server) Addr() string {
	return s.listener.Addr().String()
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

	defer func() {
		sess.mu.Lock()
		if sess.conn == conn {
			sess.conn = nil
		}
		sess.mu.Unlock()
		if sess.OnClose != nil {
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
				Data:       payload,
				Duration:   dur,
				IsKeyframe: (flags & FlagKeyframe) != 0,
				IsConfig:   (flags & FlagCodecConfig) != 0,
				CodecID:    codecID,
			})
		}
	}
}
