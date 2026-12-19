package discovery

import (
	"context"
	"encoding/json"
	"log"
	"net"
	"time"

	"astracast-core/internal/protocol"
)

const DefaultDiscoveryPort = 47777

// BeaconProvider supplies active rooms to advertise on the local network.
type BeaconProvider func() []protocol.DiscoveryBeacon

// Broadcaster periodically announces hosted AstraCast rooms over LAN UDP broadcast.
type Broadcaster struct {
	port     int
	wsPort   int
	version  string
	provider BeaconProvider
}

func NewBroadcaster(discoveryPort, wsPort int, version string, provider BeaconProvider) *Broadcaster {
	if discoveryPort <= 0 {
		discoveryPort = DefaultDiscoveryPort
	}
	return &Broadcaster{
		port:     discoveryPort,
		wsPort:   wsPort,
		version:  version,
		provider: provider,
	}
}

// Run starts broadcasting until ctx is canceled.
func (b *Broadcaster) Run(ctx context.Context) {
	ticker := time.NewTicker(2 * time.Second)
	defer ticker.Stop()

	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			b.broadcastOnce()
		}
	}
}

func (b *Broadcaster) broadcastOnce() {
	beacons := b.provider()
	if len(beacons) == 0 {
		return
	}

	targets := collectBroadcastTargets(b.port)
	if len(targets) == 0 {
		targets = append(targets, broadcastTarget{
			localIP:   PrimaryLocalIP(),
			broadcast: &net.UDPAddr{IP: net.IPv4bcast, Port: b.port},
		})
	}

	nowMs := time.Now().UnixMilli()
	for _, tgt := range targets {
		conn, err := net.DialUDP("udp4", nil, tgt.broadcast)
		if err != nil {
			continue
		}
		for _, beacon := range beacons {
			beacon.Service = "astracast"
			beacon.Version = b.version
			beacon.WSPort = b.wsPort
			beacon.HostIP = tgt.localIP
			beacon.TimestampMs = nowMs

			payload, err := json.Marshal(beacon)
			if err != nil {
				continue
			}
			_, _ = conn.Write(payload)
		}
		_ = conn.Close()
	}
}

type broadcastTarget struct {
	localIP   string
	broadcast *net.UDPAddr
}

func collectBroadcastTargets(port int) []broadcastTarget {
	ifaces, err := net.Interfaces()
	if err != nil {
		log.Printf("[discovery] failed to list interfaces: %v", err)
		return nil
	}

	var targets []broadcastTarget
	seen := make(map[string]struct{})
	for _, iface := range ifaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
			continue
		}
		addrs, err := iface.Addrs()
		if err != nil {
			continue
		}
		for _, addr := range addrs {
			ipNet, ok := addr.(*net.IPNet)
			if !ok {
				continue
			}
			ip4 := ipNet.IP.To4()
			if ip4 == nil || ip4.IsLinkLocalUnicast() {
				continue
			}
			bcast := make(net.IP, 4)
			for i := 0; i < 4; i++ {
				bcast[i] = ip4[i] | ^ipNet.Mask[i]
			}
			key := ip4.String() + "->" + bcast.String()
			if _, exists := seen[key]; exists {
				continue
			}
			seen[key] = struct{}{}
			targets = append(targets, broadcastTarget{
				localIP:   ip4.String(),
				broadcast: &net.UDPAddr{IP: bcast, Port: port},
			})
		}
	}
	return targets
}

// LocalIPv4List returns non-loopback IPv4 addresses suitable for LAN connections.
func LocalIPv4List() []string {
	ifaces, err := net.Interfaces()
	if err != nil {
		return nil
	}
	var ips []string
	for _, iface := range ifaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
			continue
		}
		addrs, err := iface.Addrs()
		if err != nil {
			continue
		}
		for _, addr := range addrs {
			ipNet, ok := addr.(*net.IPNet)
			if !ok {
				continue
			}
			ip4 := ipNet.IP.To4()
			if ip4 == nil || ip4.IsLinkLocalUnicast() {
				continue
			}
			ips = append(ips, ip4.String())
		}
	}
	return ips
}

// PrimaryLocalIP returns the preferred outbound IPv4 address.
func PrimaryLocalIP() string {
	conn, err := net.Dial("udp4", "8.8.8.8:80")
	if err == nil {
		defer conn.Close()
		if localAddr, ok := conn.LocalAddr().(*net.UDPAddr); ok {
			if ip4 := localAddr.IP.To4(); ip4 != nil {
				return ip4.String()
			}
		}
	}
	ips := LocalIPv4List()
	if len(ips) > 0 {
		return ips[0]
	}
	return "127.0.0.1"
}
