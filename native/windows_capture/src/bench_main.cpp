#include "astracast_capture.h"

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <thread>
#include <vector>

int main(int argc, char** argv) {
    int durationSec = 5;
    int width = 1920;
    int height = 1080;
    int fps = 60;
    int bitrateKbps = 10000;
    std::string ingestHost;
    int ingestPort = 0;
    std::string ingestToken;

    for (int i = 1; i < argc; ++i) {
        std::string arg = argv[i];
        if (arg == "--seconds" && i + 1 < argc) durationSec = std::atoi(argv[++i]);
        else if (arg == "--width" && i + 1 < argc) width = std::atoi(argv[++i]);
        else if (arg == "--height" && i + 1 < argc) height = std::atoi(argv[++i]);
        else if (arg == "--fps" && i + 1 < argc) fps = std::atoi(argv[++i]);
        else if (arg == "--bitrate" && i + 1 < argc) bitrateKbps = std::atoi(argv[++i]);
        else if (arg == "--ingest-host" && i + 1 < argc) ingestHost = argv[++i];
        else if (arg == "--ingest-port" && i + 1 < argc) ingestPort = std::atoi(argv[++i]);
        else if (arg == "--ingest-token" && i + 1 < argc) ingestToken = argv[++i];
    }

    std::vector<AstraSourceInfo> sources(32);
    int32_t count = astra_list_sources(sources.data(), static_cast<int32_t>(sources.size()));
    std::printf("[AstraCast Native Bench] Found %d capture sources:\n", count);
    int chosenAdapter = 0;
    int chosenOutput = 0;
    bool foundMonitor = false;
    for (int32_t i = 0; i < count; ++i) {
        const auto& s = sources[static_cast<size_t>(i)];
        std::printf("  [%d] kind=%s %dx%d primary=%d name=%s\n",
            i, s.kind == ASTRA_SOURCE_MONITOR ? "MONITOR" : "WINDOW",
            s.width, s.height, s.isPrimary, s.name);
        if (s.kind == ASTRA_SOURCE_MONITOR && (!foundMonitor || s.isPrimary)) {
            chosenAdapter = s.adapterIndex;
            chosenOutput = s.outputIndex;
            foundMonitor = true;
        }
    }

    AstraStreamConfig cfg{};
    cfg.sourceKind = ASTRA_SOURCE_MONITOR;
    cfg.adapterIndex = chosenAdapter;
    cfg.outputIndex = chosenOutput;
    cfg.targetWidth = width;
    cfg.targetHeight = height;
    cfg.targetFps = fps;
    cfg.bitrateKbps = bitrateKbps;
    cfg.preferHardware = 1;
    if (!ingestHost.empty()) {
        std::strncpy(cfg.ingestHost, ingestHost.c_str(), sizeof(cfg.ingestHost) - 1);
        cfg.ingestPort = ingestPort;
        std::strncpy(cfg.ingestToken, ingestToken.c_str(), sizeof(cfg.ingestToken) - 1);
    }

    std::printf("[AstraCast Native Bench] Starting %dx%d @ %dfps (%d kbps) for %ds...\n",
        width, height, fps, bitrateKbps, durationSec);

    if (astra_start_stream(&cfg) != 0) {
        AstraStreamStats st{};
        astra_get_stats(&st);
        std::fprintf(stderr, "Failed to start stream: %s\n", st.lastError);
        return 1;
    }

    for (int sec = 1; sec <= durationSec; ++sec) {
        std::this_thread::sleep_for(std::chrono::seconds(1));
        AstraStreamStats st{};
        astra_get_stats(&st);
        std::printf("  [t=%ds] running=%d hw=%d encoder=\"%s\" fps=%.1f encode=%.2fms bitrate=%.0fkbps frames=%llu kf=%llu\n",
            sec, st.isRunning, st.isHardwareAccelerated, st.encoderName,
            st.currentFps, st.avgEncodeMs, st.currentBitrateKbps,
            static_cast<unsigned long long>(st.framesEncoded),
            static_cast<unsigned long long>(st.keyframesSent));
        if (!st.isRunning && st.lastError[0] != '\0') {
            std::fprintf(stderr, "Stream stopped with error: %s\n", st.lastError);
            break;
        }
    }

    astra_stop_stream();
    std::printf("[AstraCast Native Bench] Done.\n");
    return 0;
}
