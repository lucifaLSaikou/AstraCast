package ingest

import (
	"encoding/binary"
	"encoding/json"
	"io"
	"net"
	"testing"
	"time"
)

func TestTCPIngestRoundTripAndKeyframeSignal(t *testing.T) {
	srv, err := NewServer()
	if err != nil {
		t.Fatalf("NewServer failed: %v", err)
	}
	defer srv.Close()

	gotFrame := make(chan EncodedFrame, 1)
	sess := &Session{
		StreamID: "st_test",
		Token:    "secret_token_123",
		OnFrame: func(f EncodedFrame) {
			gotFrame <- f
		},
	}
	srv.Register(sess)

	conn, err := net.DialTimeout("tcp4", srv.Addr(), 2*time.Second)
	if err != nil {
		t.Fatalf("dial failed: %v", err)
	}
	defer conn.Close()

	// Send handshake
	tok := []byte(sess.Token)
	var tokLen [2]byte
	binary.LittleEndian.PutUint16(tokLen[:], uint16(len(tok)))
	if _, err := conn.Write(tokLen[:]); err != nil {
		t.Fatal(err)
	}
	if _, err := conn.Write(tok); err != nil {
		t.Fatal(err)
	}

	// Send a fake Annex-B IDR frame
	payload := []byte{0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84, 0x21}
	var hdr [FrameHeaderSize]byte
	binary.LittleEndian.PutUint32(hdr[0:4], FrameMagic)
	hdr[4] = FlagKeyframe
	hdr[5] = 0
	binary.LittleEndian.PutUint32(hdr[8:12], uint32(len(payload)))
	binary.LittleEndian.PutUint32(hdr[12:16], 16667)

	if _, err := conn.Write(hdr[:]); err != nil {
		t.Fatal(err)
	}
	if _, err := conn.Write(payload); err != nil {
		t.Fatal(err)
	}

	select {
	case f := <-gotFrame:
		if !f.IsKeyframe {
			t.Fatalf("expected keyframe flag")
		}
		if len(f.Data) != len(payload) {
			t.Fatalf("expected payload len %d, got %d", len(payload), len(f.Data))
		}
		if f.Duration != 16667*time.Microsecond {
			t.Fatalf("unexpected duration: %v", f.Duration)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("timed out waiting for ingested frame")
	}

	// Verify reverse keyframe request byte ('K') arrives at encoder socket
	sess.RequestKeyframe()
	_ = conn.SetReadDeadline(time.Now().Add(2 * time.Second))
	var ctrl [1]byte
	if _, err := conn.Read(ctrl[:]); err != nil {
		t.Fatalf("failed to read keyframe signal: %v", err)
	}
	if ctrl[0] != CtrlReqKeyframe {
		t.Fatalf("expected ctrl byte %q, got %q", CtrlReqKeyframe, ctrl[0])
	}

	// Verify reverse notification frame ('N' + uint16 LE len + JSON with id)
	wantID := "ntc_test_001"
	wantTitle := "第 1 曲已结算"
	wantBody := "排名 #1 · 达成率 100.5123%"
	if err := sess.SendNotice(wantID, wantTitle, wantBody); err != nil {
		t.Fatalf("SendNotice failed: %v", err)
	}
	var nhdr [3]byte
	if _, err := io.ReadFull(conn, nhdr[:]); err != nil {
		t.Fatalf("failed to read notice header: %v", err)
	}
	if nhdr[0] != CtrlNotice {
		t.Fatalf("expected ctrl byte %q, got %q", CtrlNotice, nhdr[0])
	}
	nlen := int(binary.LittleEndian.Uint16(nhdr[1:3]))
	if nlen <= 0 || nlen > MaxNoticeBytes {
		t.Fatalf("unexpected notice length: %d", nlen)
	}
	nbuf := make([]byte, nlen)
	if _, err := io.ReadFull(conn, nbuf); err != nil {
		t.Fatalf("failed to read notice payload: %v", err)
	}
	var gotNotice struct {
		ID    string `json:"id"`
		Title string `json:"title"`
		Body  string `json:"body"`
	}
	if err := json.Unmarshal(nbuf, &gotNotice); err != nil {
		t.Fatalf("failed to unmarshal notice JSON: %v", err)
	}
	if gotNotice.ID != wantID || gotNotice.Title != wantTitle || gotNotice.Body != wantBody {
		t.Fatalf("notice mismatch: got %+v, want id=%q title=%q body=%q", gotNotice, wantID, wantTitle, wantBody)
	}

	// Verify Opus & PCM16 audio frame framing
	for _, tc := range []struct {
		name  string
		codec uint8
		data  []byte
		durUs uint32
	}{
		{"opus", CodecOpus, []byte{0xFC, 0x01, 0x02, 0x03}, 20000},
		{"pcm16", CodecPCM16, make([]byte, 3840), 20000},
	} {
		var ahdr [FrameHeaderSize]byte
		binary.LittleEndian.PutUint32(ahdr[0:4], FrameMagic)
		ahdr[4] = FlagAudio
		ahdr[5] = tc.codec
		binary.LittleEndian.PutUint32(ahdr[8:12], uint32(len(tc.data)))
		binary.LittleEndian.PutUint32(ahdr[12:16], tc.durUs)
		if _, err := conn.Write(ahdr[:]); err != nil {
			t.Fatal(err)
		}
		if _, err := conn.Write(tc.data); err != nil {
			t.Fatal(err)
		}
		select {
		case f := <-gotFrame:
			if !f.IsAudio() || f.CodecID != tc.codec || len(f.Data) != len(tc.data) {
				t.Fatalf("%s frame mismatch: isAudio=%v codec=%d len=%d", tc.name, f.IsAudio(), f.CodecID, len(f.Data))
			}
		case <-time.After(2 * time.Second):
			t.Fatalf("timed out waiting for %s audio frame", tc.name)
		}
	}
}
