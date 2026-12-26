#pragma once

#include <stdint.h>

#ifdef _WIN32
  #ifdef ASTRACAST_CAPTURE_EXPORTS
    #define ASTRA_API __declspec(dllexport)
  #else
    #define ASTRA_API __declspec(dllimport)
  #endif
#else
  #define ASTRA_API
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef enum AstraSourceKind {
    ASTRA_SOURCE_MONITOR = 0,
    ASTRA_SOURCE_WINDOW  = 1
} AstraSourceKind;

typedef struct AstraSourceInfo {
    int32_t kind;          // AstraSourceKind
    int32_t adapterIndex;  // DXGI adapter index (for monitor)
    int32_t outputIndex;   // DXGI output index (for monitor)
    uint64_t hwnd;         // Window handle (for window)
    int32_t width;
    int32_t height;
    int32_t isPrimary;
    char name[128];        // UTF-8 display name
} AstraSourceInfo;

typedef struct AstraStreamConfig {
    int32_t sourceKind;     // 0 = monitor, 1 = window
    int32_t adapterIndex;
    int32_t outputIndex;
    uint64_t hwnd;
    int32_t targetWidth;    // e.g. 1920
    int32_t targetHeight;   // e.g. 1080
    int32_t targetFps;      // e.g. 60
    int32_t bitrateKbps;    // e.g. 10000
    int32_t preferHardware; // 1 = prefer NVENC/QSV/AMF hardware MFT
    char ingestHost[64];    // e.g. "127.0.0.1" (empty = benchmark/dry-run mode)
    int32_t ingestPort;     // loopback TCP ingest port from astracast-core
    char ingestToken[128];  // per-stream auth token
    int32_t captureAudio;   // 1 = capture system loopback audio (48kHz stereo PCM16), 0 = video-only
} AstraStreamConfig;

typedef struct AstraStreamStats {
    int32_t isRunning;
    int32_t isHardwareAccelerated;
    int32_t encodedWidth;
    int32_t encodedHeight;
    double currentFps;
    double avgEncodeMs;
    double currentBitrateKbps;
    uint64_t framesCaptured;
    uint64_t framesEncoded;
    uint64_t keyframesSent;
    uint64_t bytesSent;
    char encoderName[128];
    char lastError[256];
} AstraStreamStats;

// Enumerates available monitors and capturable top-level windows.
// Returns total number of sources written to outSources (up to maxSources).
ASTRA_API int32_t astra_list_sources(AstraSourceInfo* outSources, int32_t maxSources);

// Starts the native capture + hardware H.264 encoding pipeline.
// Returns 0 on success, negative error code on failure.
ASTRA_API int32_t astra_start_stream(const AstraStreamConfig* config);

// Stops the active capture + encoding pipeline cleanly.
ASTRA_API void astra_stop_stream(void);

// Forces the encoder to emit an IDR keyframe on the next frame.
ASTRA_API void astra_request_keyframe(void);

// Dynamically adjusts target bitrate (kbps) without restarting capture.
ASTRA_API void astra_set_bitrate(int32_t bitrateKbps);

// Copies live pipeline telemetry into outStats.
ASTRA_API void astra_get_stats(AstraStreamStats* outStats);

#ifdef __cplusplus
}
#endif
