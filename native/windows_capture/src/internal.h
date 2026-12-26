#pragma once

#include "astracast_capture.h"

#include <atomic>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

namespace astracast {

struct Nv12Frame {
    int width = 0;
    int height = 0;
    std::vector<uint8_t> data; // Y plane (w*h) followed by interleaved UV plane (w*h/2)
    int64_t timestampHns = 0;  // 100-nanosecond units for Media Foundation
};

struct EncodedPacket {
    std::vector<uint8_t> data;
    uint32_t durationUs = 16667;
    bool isKeyframe = false;
    bool isConfig = false;
};

class ScreenCapturer {
public:
    virtual ~ScreenCapturer() = default;
    virtual bool Initialize(const AstraStreamConfig& cfg, std::string& errOut) = 0;
    // Captures a frame converted & scaled to NV12 targetWidth x targetHeight.
    // Returns true if outFrame contains valid pixels (new or repeated static frame).
    virtual bool CaptureNv12(Nv12Frame& outFrame, int timeoutMs, std::string& errOut) = 0;
    virtual void Shutdown() = 0;
};

std::unique_ptr<ScreenCapturer> CreateScreenCapturer(const AstraStreamConfig& cfg);

class H264MftEncoder {
public:
    H264MftEncoder();
    ~H264MftEncoder();

    bool Initialize(int width, int height, int fps, int bitrateKbps, bool preferHardware, std::string& errOut);
    bool Encode(const Nv12Frame& frame, std::vector<EncodedPacket>& outPackets, double& encodeMsOut, std::string& errOut);
    void RequestKeyframe();
    void SetBitrateKbps(int bitrateKbps);
    void Shutdown();

    bool IsHardwareAccelerated() const { return isHardware_; }
    std::string EncoderName() const { return encoderName_; }

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
    bool isHardware_ = false;
    std::string encoderName_;
};

class TcpIngestSender {
public:
    TcpIngestSender();
    ~TcpIngestSender();

    bool Connect(const std::string& host, int port, const std::string& token, std::string& errOut);
    bool SendFrame(const EncodedPacket& pkt, std::string& errOut);
    bool SendAudioPcm16(const uint8_t* data, size_t len, uint32_t durationUs);
    // Polls reverse control bytes ('K' keyframe, 'B' bitrate) without blocking.
    void PollControl(const std::function<void()>& onKeyframe, const std::function<void(uint32_t)>& onBitrate);
    void Close();
    bool IsConnected() const;

private:
    std::mutex sendMu_;
    uintptr_t sock_ = ~static_cast<uintptr_t>(0);
    bool wsaInit_ = false;
};

class WasapiLoopbackCapturer {
public:
    WasapiLoopbackCapturer();
    ~WasapiLoopbackCapturer();

    bool Start(const std::function<void(const uint8_t* data, size_t len, uint32_t durationUs)>& onPcmFrame, std::string& errOut);
    void Stop();

private:
    void CaptureLoop();

    std::atomic<bool> stopFlag_{ false };
    std::thread worker_;
    std::function<void(const uint8_t*, size_t, uint32_t)> onPcmFrame_;
};

// Shared BGRA -> NV12 conversion + bilinear resize helper (fast fixed-point integer path).
void ConvertBgraToNv12Scaled(
    const uint8_t* bgra,
    int srcWidth,
    int srcHeight,
    int srcStride,
    bool bottomUp,
    uint8_t* dstNv12,
    int dstWidth,
    int dstHeight
);

std::string WideToUtf8(const std::wstring& w);

} // namespace astracast
