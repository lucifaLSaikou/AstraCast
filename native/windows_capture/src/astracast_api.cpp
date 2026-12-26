#include "internal.h"

#include <windows.h>
#include <objbase.h>
#include <avrt.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

namespace astracast {

namespace {

class PipelineController {
public:
    int32_t Start(const AstraStreamConfig& cfg) {
        Stop();

        {
            std::lock_guard<std::mutex> lk(statsMu_);
            stats_ = AstraStreamStats{};
            stats_.encodedWidth = (cfg.targetWidth > 0 ? cfg.targetWidth : 1920) & ~1;
            stats_.encodedHeight = (cfg.targetHeight > 0 ? cfg.targetHeight : 1080) & ~1;
        }

        cfg_ = cfg;
        if (cfg_.targetWidth <= 0) cfg_.targetWidth = 1920;
        if (cfg_.targetHeight <= 0) cfg_.targetHeight = 1080;
        if (cfg_.targetFps <= 0) cfg_.targetFps = 60;
        if (cfg_.bitrateKbps <= 0) cfg_.bitrateKbps = 10000;

        stopFlag_.store(false);
        forceKeyframe_.store(true);
        pendingBitrate_.store(0);

        worker_ = std::thread([this]() { WorkerLoop(); });

        // Wait briefly for initialization to report ready or fail
        for (int i = 0; i < 100; ++i) {
            {
                std::lock_guard<std::mutex> lk(statsMu_);
                if (stats_.isRunning) return 0;
                if (stats_.lastError[0] != '\0') return -1;
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(15));
        }
        return 0;
    }

    void Stop() {
        stopFlag_.store(true);
        if (worker_.joinable()) {
            worker_.join();
        }
        std::lock_guard<std::mutex> lk(statsMu_);
        stats_.isRunning = 0;
    }

    void RequestKeyframe() {
        forceKeyframe_.store(true);
    }

    void SetBitrate(int32_t kbps) {
        pendingBitrate_.store(std::clamp(kbps, 500, 50000));
    }

    void GetStats(AstraStreamStats& out) {
        std::lock_guard<std::mutex> lk(statsMu_);
        out = stats_;
    }

private:
    void SetError(const std::string& msg) {
        std::lock_guard<std::mutex> lk(statsMu_);
        size_t n = std::min(sizeof(stats_.lastError) - 1, msg.size());
        std::memcpy(stats_.lastError, msg.data(), n);
        stats_.lastError[n] = '\0';
        stats_.isRunning = 0;
    }

    void WorkerLoop() {
        HRESULT comHr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
        DWORD mmcssTaskIdx = 0;
        HANDLE mmcssHandle = AvSetMmThreadCharacteristicsW(L"Games", &mmcssTaskIdx);

        auto capturer = CreateScreenCapturer(cfg_);
        std::string err;
        if (!capturer || !capturer->Initialize(cfg_, err)) {
            SetError("Capture init failed: " + err);
            if (mmcssHandle) AvRevertMmThreadCharacteristics(mmcssHandle);
            if (SUCCEEDED(comHr)) CoUninitialize();
            return;
        }

        H264MftEncoder encoder;
        if (!encoder.Initialize(
            cfg_.targetWidth,
            cfg_.targetHeight,
            cfg_.targetFps,
            cfg_.bitrateKbps,
            cfg_.preferHardware != 0,
            err
        )) {
            capturer->Shutdown();
            SetError("Encoder init failed: " + err);
            if (mmcssHandle) AvRevertMmThreadCharacteristics(mmcssHandle);
            if (SUCCEEDED(comHr)) CoUninitialize();
            return;
        }

        TcpIngestSender sender;
        WasapiLoopbackCapturer audioCapturer;
        bool hasIngest = (cfg_.ingestHost[0] != '\0' && cfg_.ingestPort > 0);
        if (hasIngest) {
            if (!sender.Connect(cfg_.ingestHost, cfg_.ingestPort, cfg_.ingestToken, err)) {
                encoder.Shutdown();
                capturer->Shutdown();
                SetError("Ingest connect failed: " + err);
                if (mmcssHandle) AvRevertMmThreadCharacteristics(mmcssHandle);
                if (SUCCEEDED(comHr)) CoUninitialize();
                return;
            }
            if (cfg_.captureAudio != 0) {
                std::string audioErr;
                audioCapturer.Start(
                    [&sender](const uint8_t* data, size_t len, uint32_t durationUs) {
                        sender.SendAudioPcm16(data, len, durationUs);
                    },
                    audioErr
                );
            }
        }

        {
            std::lock_guard<std::mutex> lk(statsMu_);
            stats_.isRunning = 1;
            stats_.isHardwareAccelerated = encoder.IsHardwareAccelerated() ? 1 : 0;
            std::string ename = encoder.EncoderName();
            size_t n = std::min(sizeof(stats_.encoderName) - 1, ename.size());
            std::memcpy(stats_.encoderName, ename.data(), n);
            stats_.encoderName[n] = '\0';
            stats_.lastError[0] = '\0';
        }

        const auto frameInterval = std::chrono::microseconds(1000000 / std::max(1, cfg_.targetFps));
        auto startTime = std::chrono::steady_clock::now();
        auto nextFrameTime = startTime;
        auto windowStart = startTime;
        uint64_t windowFrames = 0;
        uint64_t windowBytes = 0;
        double emaEncodeMs = 0.0;

        Nv12Frame frame;
        std::vector<EncodedPacket> packets;

        while (!stopFlag_.load()) {
            auto now = std::chrono::steady_clock::now();
            if (now < nextFrameTime) {
                auto remainUs = std::chrono::duration_cast<std::chrono::microseconds>(nextFrameTime - now).count();
                if (remainUs > 1500) {
                    std::this_thread::sleep_for(std::chrono::microseconds(remainUs - 1000));
                }
                while (std::chrono::steady_clock::now() < nextFrameTime) {
                    std::this_thread::yield();
                }
            }
            nextFrameTime += frameInterval;
            auto afterWait = std::chrono::steady_clock::now();
            if (afterWait > nextFrameTime + frameInterval * 2) {
                nextFrameTime = afterWait;
            }

            if (hasIngest) {
                sender.PollControl(
                    [this]() { forceKeyframe_.store(true); },
                    [this](uint32_t kbps) { pendingBitrate_.store(static_cast<int32_t>(kbps)); }
                );
            }

            if (forceKeyframe_.exchange(false)) {
                encoder.RequestKeyframe();
            }
            int32_t newBr = pendingBitrate_.exchange(0);
            if (newBr > 0) {
                encoder.SetBitrateKbps(newBr);
            }

            int capTimeoutMs = std::max(1, static_cast<int>(frameInterval.count() / 2000));
            if (!capturer->CaptureNv12(frame, capTimeoutMs, err)) {
                SetError("Capture error: " + err);
                break;
            }

            auto elapsedHns = std::chrono::duration_cast<std::chrono::nanoseconds>(
                std::chrono::steady_clock::now() - startTime
            ).count() / 100;
            frame.timestampHns = elapsedHns;

            double encodeMs = 0.0;
            if (!encoder.Encode(frame, packets, encodeMs, err)) {
                SetError("Encode error: " + err);
                break;
            }
            emaEncodeMs = (emaEncodeMs == 0.0) ? encodeMs : (emaEncodeMs * 0.85 + encodeMs * 0.15);

            uint64_t pktBytes = 0;
            uint64_t kfCount = 0;
            bool sendFailed = false;
            for (const auto& pkt : packets) {
                pktBytes += pkt.data.size();
                if (pkt.isKeyframe) kfCount++;
                if (hasIngest) {
                    if (!sender.SendFrame(pkt, err)) {
                        SetError("Ingest send error: " + err);
                        sendFailed = true;
                        break;
                    }
                }
            }
            if (sendFailed) break;

            windowFrames++;
            windowBytes += pktBytes;

            auto statNow = std::chrono::steady_clock::now();
            double windowSec = std::chrono::duration<double>(statNow - windowStart).count();

            {
                std::lock_guard<std::mutex> lk(statsMu_);
                stats_.framesCaptured++;
                stats_.framesEncoded += packets.size();
                stats_.keyframesSent += kfCount;
                stats_.bytesSent += pktBytes;
                stats_.avgEncodeMs = emaEncodeMs;
                if (windowSec >= 0.5) {
                    stats_.currentFps = static_cast<double>(windowFrames) / windowSec;
                    stats_.currentBitrateKbps = (static_cast<double>(windowBytes) * 8.0 / 1000.0) / windowSec;
                    windowStart = statNow;
                    windowFrames = 0;
                    windowBytes = 0;
                }
            }
        }

        audioCapturer.Stop();
        sender.Close();
        encoder.Shutdown();
        capturer->Shutdown();

        {
            std::lock_guard<std::mutex> lk(statsMu_);
            stats_.isRunning = 0;
        }
        if (mmcssHandle) AvRevertMmThreadCharacteristics(mmcssHandle);
        if (SUCCEEDED(comHr)) CoUninitialize();
    }

    AstraStreamConfig cfg_{};
    std::atomic<bool> stopFlag_{ false };
    std::atomic<bool> forceKeyframe_{ false };
    std::atomic<int32_t> pendingBitrate_{ 0 };
    std::thread worker_;
    std::mutex statsMu_;
    AstraStreamStats stats_{};
};

PipelineController& GetController() {
    static PipelineController ctrl;
    return ctrl;
}

} // namespace
} // namespace astracast

extern "C" {

ASTRA_API int32_t astra_start_stream(const AstraStreamConfig* config) {
    if (!config) return -2;
    return astracast::GetController().Start(*config);
}

ASTRA_API void astra_stop_stream(void) {
    astracast::GetController().Stop();
}

ASTRA_API void astra_request_keyframe(void) {
    astracast::GetController().RequestKeyframe();
}

ASTRA_API void astra_set_bitrate(int32_t bitrateKbps) {
    astracast::GetController().SetBitrate(bitrateKbps);
}

ASTRA_API void astra_get_stats(AstraStreamStats* outStats) {
    if (!outStats) return;
    astracast::GetController().GetStats(*outStats);
}

} // extern "C"
