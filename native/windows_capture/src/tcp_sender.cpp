#include "internal.h"

#include <winsock2.h>
#include <ws2tcpip.h>

#include <cstring>

namespace astracast {

namespace {
constexpr uint32_t kFrameMagic = 0x41535452; // "ASTR"
constexpr uint8_t kFlagKeyframe = 1 << 0;
constexpr uint8_t kFlagCodecConfig = 1 << 1;
constexpr uint8_t kFlagAudio = 1 << 2;
constexpr uint8_t kCodecPcm16 = 3;

bool SendAll(SOCKET s, const uint8_t* data, size_t len) {
    size_t sent = 0;
    while (sent < len) {
        int n = send(s, reinterpret_cast<const char*>(data + sent), static_cast<int>(len - sent), 0);
        if (n <= 0) {
            return false;
        }
        sent += static_cast<size_t>(n);
    }
    return true;
}
} // namespace

TcpIngestSender::TcpIngestSender() {
    WSADATA wsa{};
    if (WSAStartup(MAKEWORD(2, 2), &wsa) == 0) {
        wsaInit_ = true;
    }
}

TcpIngestSender::~TcpIngestSender() {
    Close();
    if (wsaInit_) {
        WSACleanup();
    }
}

bool TcpIngestSender::Connect(const std::string& host, int port, const std::string& token, std::string& errOut) {
    Close();
    if (!wsaInit_) {
        errOut = "WSAStartup failed";
        return false;
    }

    SOCKET s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (s == INVALID_SOCKET) {
        errOut = "socket() failed";
        return false;
    }

    int one = 1;
    setsockopt(s, IPPROTO_TCP, TCP_NODELAY, reinterpret_cast<const char*>(&one), sizeof(one));
    int sndBuf = 2 * 1024 * 1024;
    setsockopt(s, SOL_SOCKET, SO_SNDBUF, reinterpret_cast<const char*>(&sndBuf), sizeof(sndBuf));

    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(static_cast<uint16_t>(port));
    if (inet_pton(AF_INET, host.c_str(), &addr.sin_addr) != 1) {
        closesocket(s);
        errOut = "invalid ingest host IP: " + host;
        return false;
    }

    if (connect(s, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) != 0) {
        int werr = WSAGetLastError();
        closesocket(s);
        errOut = "connect to ingest failed, WSA error=" + std::to_string(werr);
        return false;
    }

    // Handshake: uint16 LE tokenLen + token bytes
    uint16_t tokLen = static_cast<uint16_t>(token.size());
    uint8_t hdr[2] = {
        static_cast<uint8_t>(tokLen & 0xFF),
        static_cast<uint8_t>((tokLen >> 8) & 0xFF)
    };
    if (!SendAll(s, hdr, 2) || !SendAll(s, reinterpret_cast<const uint8_t*>(token.data()), token.size())) {
        closesocket(s);
        errOut = "failed to send ingest handshake";
        return false;
    }

    sock_ = static_cast<uintptr_t>(s);
    return true;
}

bool TcpIngestSender::SendFrame(const EncodedPacket& pkt, std::string& errOut) {
    if (!IsConnected()) {
        errOut = "ingest socket not connected";
        return false;
    }
    if (pkt.data.empty()) {
        return true;
    }

    uint8_t hdr[16]{};
    uint32_t magic = kFrameMagic;
    uint8_t flags = 0;
    if (pkt.isKeyframe) flags |= kFlagKeyframe;
    if (pkt.isConfig) flags |= kFlagCodecConfig;
    uint32_t len = static_cast<uint32_t>(pkt.data.size());
    uint32_t dur = pkt.durationUs;

    std::memcpy(hdr + 0, &magic, 4);
    hdr[4] = flags;
    hdr[5] = 0; // H.264
    std::memcpy(hdr + 8, &len, 4);
    std::memcpy(hdr + 12, &dur, 4);

    std::lock_guard<std::mutex> lk(sendMu_);
    SOCKET s = static_cast<SOCKET>(sock_);
    if (sock_ == ~static_cast<uintptr_t>(0)) {
        errOut = "ingest socket not connected";
        return false;
    }
    if (!SendAll(s, hdr, sizeof(hdr)) || !SendAll(s, pkt.data.data(), pkt.data.size())) {
        errOut = "ingest socket write failed";
        closesocket(s);
        sock_ = ~static_cast<uintptr_t>(0);
        return false;
    }
    return true;
}

bool TcpIngestSender::SendAudioPcm16(const uint8_t* data, size_t len, uint32_t durationUs) {
    if (!data || len == 0) return true;
    uint8_t hdr[16]{};
    uint32_t magic = kFrameMagic;
    uint32_t payloadLen = static_cast<uint32_t>(len);

    std::memcpy(hdr + 0, &magic, 4);
    hdr[4] = kFlagAudio;
    hdr[5] = kCodecPcm16;
    std::memcpy(hdr + 8, &payloadLen, 4);
    std::memcpy(hdr + 12, &durationUs, 4);

    std::lock_guard<std::mutex> lk(sendMu_);
    if (sock_ == ~static_cast<uintptr_t>(0)) return false;
    SOCKET s = static_cast<SOCKET>(sock_);
    if (!SendAll(s, hdr, sizeof(hdr)) || !SendAll(s, data, len)) {
        closesocket(s);
        sock_ = ~static_cast<uintptr_t>(0);
        return false;
    }
    return true;
}

void TcpIngestSender::PollControl(
    const std::function<void()>& onKeyframe,
    const std::function<void(uint32_t)>& onBitrate
) {
    if (!IsConnected()) return;
    SOCKET s = static_cast<SOCKET>(sock_);

    for (int iter = 0; iter < 8; ++iter) {
        fd_set rfds;
        FD_ZERO(&rfds);
        FD_SET(s, &rfds);
        timeval tv{ 0, 0 };
        int ready = select(0, &rfds, nullptr, nullptr, &tv);
        if (ready <= 0) {
            break;
        }
        uint8_t cmd = 0;
        int n = recv(s, reinterpret_cast<char*>(&cmd), 1, 0);
        if (n <= 0) {
            break;
        }
        if (cmd == 'K') {
            if (onKeyframe) onKeyframe();
        } else if (cmd == 'B') {
            uint8_t b[4]{};
            int got = 0;
            while (got < 4) {
                int r = recv(s, reinterpret_cast<char*>(b + got), 4 - got, 0);
                if (r <= 0) break;
                got += r;
            }
            if (got == 4 && onBitrate) {
                uint32_t kbps = 0;
                std::memcpy(&kbps, b, 4);
                onBitrate(kbps);
            }
        }
    }
}

void TcpIngestSender::Close() {
    std::lock_guard<std::mutex> lk(sendMu_);
    if (sock_ != ~static_cast<uintptr_t>(0)) {
        closesocket(static_cast<SOCKET>(sock_));
        sock_ = ~static_cast<uintptr_t>(0);
    }
}

bool TcpIngestSender::IsConnected() const {
    return sock_ != ~static_cast<uintptr_t>(0);
}

} // namespace astracast
