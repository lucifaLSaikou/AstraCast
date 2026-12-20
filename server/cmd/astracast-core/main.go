package main

import (
	"context"
	"flag"
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"syscall"
	"time"

	"astracast-core/internal/bridge"
	"astracast-core/internal/discovery"
	"astracast-core/internal/duelweb"
	"astracast-core/internal/ingest"
	"astracast-core/internal/protocol"
	"astracast-core/internal/sfu"
	"astracast-core/internal/signaling"
)

func main() {
	mode := flag.String("mode", "host", "server mode: host (embedded LAN/direct host), relay (dedicated cloud SFU), or edge-push (Windows native encoder WebRTC bridge)")
	addr := flag.String("addr", ":7788", "HTTP/WebSocket listen address")
	publicIP := flag.String("public-ip", "", "public IPv4 for NAT 1:1 ICE mapping (recommended for cloud relay mode)")
	udpRange := flag.String("udp-range", "", "optional WebRTC UDP port range e.g. 50000-50100")
	stunURLs := flag.String("stun", "stun:stun.l.google.com:19302,stun:stun1.l.google.com:19302", "comma-separated STUN URLs")
	turnURL := flag.String("turn", "", "optional TURN server URL e.g. turn:host:3478")
	turnUser := flag.String("turn-user", "", "optional TURN username")
	turnPass := flag.String("turn-pass", "", "optional TURN credential")
	discoveryPort := flag.Int("discovery-port", discovery.DefaultDiscoveryPort, "LAN UDP discovery broadcast port")
	noDiscovery := flag.Bool("no-discovery", false, "disable LAN UDP room discovery broadcaster")
	enableIngest := flag.Bool("native-ingest", true, "enable native hardware encoder ingest TCP listener (Windows NVENC & iOS ReplayKit)")
	ingestAddr := flag.String("ingest-addr", "", "optional TCP listen address for native ingest (default 0.0.0.0:7789 with ephemeral fallback)")
	coversDir := flag.String("covers-dir", "", "optional directory containing official AstroDX cover thumbnails for /api/duel/cover/")
	flag.Parse()

	if *mode == "edge-push" {
		if err := bridge.RunEdgePush(); err != nil {
			log.Fatalf("[astracast-core] edge-push failed: %v", err)
		}
		return
	}

	var iceServers []protocol.IceServerConfig
	for _, raw := range strings.Split(*stunURLs, ",") {
		u := strings.TrimSpace(raw)
		if u != "" {
			iceServers = append(iceServers, protocol.IceServerConfig{URLs: []string{u}})
		}
	}
	if strings.TrimSpace(*turnURL) != "" {
		iceServers = append(iceServers, protocol.IceServerConfig{
			URLs:       []string{strings.TrimSpace(*turnURL)},
			Username:   *turnUser,
			Credential: *turnPass,
		})
	}

	var minPort, maxPort uint16
	if *udpRange != "" {
		parts := strings.Split(*udpRange, "-")
		if len(parts) == 2 {
			lo, err1 := strconv.Atoi(strings.TrimSpace(parts[0]))
			hi, err2 := strconv.Atoi(strings.TrimSpace(parts[1]))
			if err1 == nil && err2 == nil && lo > 0 && hi >= lo && hi <= 65535 {
				minPort = uint16(lo)
				maxPort = uint16(hi)
			}
		}
	}

	ln, err := net.Listen("tcp", *addr)
	if err != nil {
		log.Fatalf("[astracast-core] failed to listen on %s: %v", *addr, err)
	}
	boundPort := ln.Addr().(*net.TCPAddr).Port

	sfuEngine, err := sfu.NewEngine(sfu.Config{
		PublicIP:   strings.TrimSpace(*publicIP),
		UDPMinPort: minPort,
		UDPMaxPort: maxPort,
		IceServers: iceServers,
	})
	if err != nil {
		log.Fatalf("[astracast-core] failed to init SFU engine: %v", err)
	}

	var ingestSrv *ingest.Server
	ingestPort := 0
	if *enableIngest {
		listenAddr := strings.TrimSpace(*ingestAddr)
		if listenAddr != "" {
			ingestSrv, err = ingest.NewServerWithAddr(listenAddr)
		} else {
			ingestSrv, err = ingest.NewServerWithAddr("0.0.0.0:7789")
			if err != nil {
				ingestSrv, err = ingest.NewServerWithAddr("0.0.0.0:0")
			}
		}
		if err != nil {
			log.Fatalf("[astracast-core] failed to start native ingest server: %v", err)
		}
		defer ingestSrv.Close()
		ingestPort = ingestSrv.Port()
		log.Printf("[astracast-core] native hardware ingest listening on %s (port=%d)", ingestSrv.Addr(), ingestPort)
	}

	hub := signaling.NewHub(signaling.HubConfig{
		ServerMode: *mode,
		Port:       boundPort,
		IceServers: iceServers,
	}, sfuEngine, ingestSrv)

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	if !*noDiscovery && *mode == "host" {
		bcast := discovery.NewBroadcaster(*discoveryPort, boundPort, signaling.Version, hub.DiscoveryBeacons)
		go bcast.Run(ctx)
		log.Printf("[astracast-core] LAN starfield discovery active on UDP :%d", *discoveryPort)
	}

	mux := http.NewServeMux()
	mux.HandleFunc("/ws", hub.HandleWS)
	mux.HandleFunc("/api/info", hub.HandleInfo)
	duelweb.NewHandler(*coversDir).Register(mux)
	mux.HandleFunc("/health", func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("ok"))
	})

	httpSrv := &http.Server{
		Handler:           withCORS(mux),
		ReadHeaderTimeout: 10 * time.Second,
	}

	go func() {
		log.Printf("[astracast-core] v%s running in %s mode on %s (LAN IPs: %v)",
			signaling.Version, *mode, ln.Addr().String(), discovery.LocalIPv4List())
		// Emit structured ready line for embedded Windows host launcher parsing.
		fmt.Printf("ASTRACAST_READY port=%d mode=%s ingestPort=%d\n", boundPort, *mode, ingestPort)
		if err := httpSrv.Serve(ln); err != nil && err != http.ErrServerClosed {
			log.Fatalf("[astracast-core] serve error: %v", err)
		}
	}()

	sigCh := make(chan os.Signal, 1)
	signal.Notify(sigCh, syscall.SIGINT, syscall.SIGTERM)
	<-sigCh

	log.Printf("[astracast-core] shutting down...")
	cancel()
	shutdownCtx, shutdownCancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer shutdownCancel()
	_ = httpSrv.Shutdown(shutdownCtx)
}

func withCORS(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Access-Control-Allow-Origin", "*")
		w.Header().Set("Access-Control-Allow-Headers", "Content-Type")
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		next.ServeHTTP(w, r)
	})
}
