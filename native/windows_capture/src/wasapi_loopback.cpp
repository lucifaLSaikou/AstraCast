#include "internal.h"

#include <windows.h>
#include <mmdeviceapi.h>
#include <audioclient.h>
#include <objbase.h>

#include <algorithm>
#include <chrono>
#include <cstring>
#include <vector>

namespace astracast {

namespace {
constexpr uint32_t kTargetSampleRate = 48000;
constexpr uint16_t kTargetChannels = 2;
constexpr uint16_t kTargetBits = 16;
constexpr size_t kFrameSamples = 960; // 20ms @ 48kHz
constexpr size_t kFrameBytes = kFrameSamples * kTargetChannels * (kTargetBits / 8); // 3840 bytes
constexpr DWORD kAutoConvertFlags = 0x80000000u | 0x08000000u; // AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | SRC_DEFAULT_QUALITY
} // namespace

WasapiLoopbackCapturer::WasapiLoopbackCapturer() = default;

WasapiLoopbackCapturer::~WasapiLoopbackCapturer() {
    Stop();
}

bool WasapiLoopbackCapturer::Start(
    const std::function<void(const uint8_t* data, size_t len, uint32_t durationUs)>& onPcmFrame,
    std::string& errOut
) {
    Stop();
    if (!onPcmFrame) {
        errOut = "empty audio callback";
        return false;
    }
    onPcmFrame_ = onPcmFrame;
    stopFlag_.store(false);
    worker_ = std::thread([this]() { CaptureLoop(); });
    return true;
}

void WasapiLoopbackCapturer::Stop() {
    stopFlag_.store(true);
    if (worker_.joinable()) {
        worker_.join();
    }
    onPcmFrame_ = nullptr;
}

void WasapiLoopbackCapturer::CaptureLoop() {
    HRESULT comHr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);

    IMMDeviceEnumerator* enumerator = nullptr;
    IMMDevice* device = nullptr;
    IAudioClient* audioClient = nullptr;
    IAudioCaptureClient* captureClient = nullptr;

    HRESULT hr = CoCreateInstance(
        __uuidof(MMDeviceEnumerator),
        nullptr,
        CLSCTX_ALL,
        __uuidof(IMMDeviceEnumerator),
        reinterpret_cast<void**>(&enumerator)
    );
    if (SUCCEEDED(hr) && enumerator) {
        hr = enumerator->GetDefaultAudioEndpoint(eRender, eConsole, &device);
    }
    if (SUCCEEDED(hr) && device) {
        hr = device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, reinterpret_cast<void**>(&audioClient));
    }

    WAVEFORMATEX targetFmt{};
    targetFmt.wFormatTag = WAVE_FORMAT_PCM;
    targetFmt.nChannels = kTargetChannels;
    targetFmt.nSamplesPerSec = kTargetSampleRate;
    targetFmt.wBitsPerSample = kTargetBits;
    targetFmt.nBlockAlign = (kTargetChannels * kTargetBits) / 8;
    targetFmt.nAvgBytesPerSec = kTargetSampleRate * targetFmt.nBlockAlign;
    targetFmt.cbSize = 0;

    if (SUCCEEDED(hr) && audioClient) {
        REFERENCE_TIME hnsBuffer = 400000; // 40ms ring
        hr = audioClient->Initialize(
            AUDCLNT_SHAREMODE_SHARED,
            AUDCLNT_STREAMFLAGS_LOOPBACK | kAutoConvertFlags,
            hnsBuffer,
            0,
            &targetFmt,
            nullptr
        );
        if (FAILED(hr)) {
            // Fallback without AUTOCONVERTPCM if driver rejects it
            hr = audioClient->Initialize(
                AUDCLNT_SHAREMODE_SHARED,
                AUDCLNT_STREAMFLAGS_LOOPBACK,
                hnsBuffer,
                0,
                &targetFmt,
                nullptr
            );
        }
    }
    if (SUCCEEDED(hr) && audioClient) {
        hr = audioClient->GetService(__uuidof(IAudioCaptureClient), reinterpret_cast<void**>(&captureClient));
    }
    if (SUCCEEDED(hr) && audioClient && captureClient) {
        hr = audioClient->Start();
    }

    if (SUCCEEDED(hr) && captureClient) {
        std::vector<uint8_t> accum;
        accum.reserve(kFrameBytes * 4);

        while (!stopFlag_.load()) {
            UINT32 packetFrames = 0;
            HRESULT qhr = captureClient->GetNextPacketSize(&packetFrames);
            if (FAILED(qhr)) {
                break;
            }
            if (packetFrames == 0) {
                std::this_thread::sleep_for(std::chrono::milliseconds(4));
                continue;
            }

            while (packetFrames > 0 && !stopFlag_.load()) {
                BYTE* pData = nullptr;
                UINT32 framesRead = 0;
                DWORD flags = 0;
                if (FAILED(captureClient->GetBuffer(&pData, &framesRead, &flags, nullptr, nullptr))) {
                    break;
                }
                size_t byteCount = static_cast<size_t>(framesRead) * targetFmt.nBlockAlign;
                if (byteCount > 0) {
                    if ((flags & AUDCLNT_BUFFERFLAGS_SILENT) != 0 || pData == nullptr) {
                        accum.insert(accum.end(), byteCount, 0);
                    } else {
                        accum.insert(accum.end(), pData, pData + byteCount);
                    }
                }
                captureClient->ReleaseBuffer(framesRead);

                while (accum.size() >= kFrameBytes) {
                    if (onPcmFrame_) {
                        onPcmFrame_(accum.data(), kFrameBytes, 20000);
                    }
                    accum.erase(accum.begin(), accum.begin() + static_cast<ptrdiff_t>(kFrameBytes));
                }
                // Cap buffered backlog at 160ms
                if (accum.size() > kFrameBytes * 8) {
                    accum.erase(accum.begin(), accum.begin() + static_cast<ptrdiff_t>(accum.size() - kFrameBytes * 4));
                }

                if (FAILED(captureClient->GetNextPacketSize(&packetFrames))) {
                    packetFrames = 0;
                }
            }
        }
        audioClient->Stop();
    }

    if (captureClient) captureClient->Release();
    if (audioClient) audioClient->Release();
    if (device) device->Release();
    if (enumerator) enumerator->Release();
    if (SUCCEEDED(comHr)) CoUninitialize();
}

} // namespace astracast
