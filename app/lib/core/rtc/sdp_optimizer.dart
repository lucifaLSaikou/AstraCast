/// Optimizes WebRTC SDP for ultra-high-clarity 1080p60fps H.264 screen sharing.
///
/// 1. Moves H264 payload types to the front of the `m=video` line so all 3 platforms
///    (Windows NVENC/D3D11, Android MediaCodec, iOS VideoToolbox) engage hardware acceleration.
/// 2. Injects `b=AS` and `x-google-max-bitrate` / `x-google-start-bitrate` parameters
///    so WebRTC ramps rapidly to the configured 8~15 Mbps target instead of capping low.
class SdpOptimizer {
  SdpOptimizer._();

  static String optimizeVideoSdp(
    String sdp, {
    required int maxBitrateKbps,
    int? startBitrateKbps,
    bool preferH264 = true,
  }) {
    final lines = sdp.split('\r\n');
    if (lines.length < 4) return sdp;

    // Gentle congestion-friendly ramp: low min-bitrate lets WebRTC GCC adapt cleanly
    // down to 3-5 Mbps cloud links instead of starving & freezing the decoder.
    final startKbps = startBitrateKbps ?? (maxBitrateKbps * 0.45).round().clamp(600, 4000);
    final minKbps = (maxBitrateKbps * 0.12).round().clamp(300, 1000);

    // Find video section bounds and collect H264 payload types
    int videoIdx = -1;
    int videoEnd = lines.length;
    final h264Payloads = <String>[];

    for (int i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (line.startsWith('m=video ')) {
        videoIdx = i;
      } else if (videoIdx >= 0 && line.startsWith('m=')) {
        videoEnd = i;
        break;
      } else if (videoIdx >= 0 && line.startsWith('a=rtpmap:')) {
        final upper = line.toUpperCase();
        if (upper.contains('H264/90000')) {
          final colonIdx = line.indexOf(':');
          final spaceIdx = line.indexOf(' ');
          if (colonIdx > 0 && spaceIdx > colonIdx) {
            h264Payloads.add(line.substring(colonIdx + 1, spaceIdx));
          }
        }
      }
    }

    if (videoIdx < 0) return sdp;

    // 1. Reorder m=video payload types to prefer H.264
    if (preferH264 && h264Payloads.isNotEmpty) {
      final parts = lines[videoIdx].split(' ');
      if (parts.length > 3) {
        final header = parts.sublist(0, 3);
        final payloads = parts.sublist(3);
        final preferred = <String>[];
        final rest = <String>[];
        for (final pt in payloads) {
          if (h264Payloads.contains(pt)) {
            preferred.add(pt);
          } else {
            rest.add(pt);
          }
        }
        lines[videoIdx] = [...header, ...preferred, ...rest].join(' ');
      }
    }

    // 2. Tune bitrate hints inside the video media section
    final output = <String>[];
    bool insertedBand = false;

    for (int i = 0; i < lines.length; i++) {
      final line = lines[i];

      if (i > videoIdx && i < videoEnd) {
        // Replace existing b=AS / b=TIAS if present
        if (line.startsWith('b=AS:')) {
          output.add('b=AS:$maxBitrateKbps');
          insertedBand = true;
          continue;
        }
        if (line.startsWith('c=IN ') && !insertedBand) {
          output.add(line);
          output.add('b=AS:$maxBitrateKbps');
          insertedBand = true;
          continue;
        }
        if (line.startsWith('a=fmtp:')) {
          final colonIdx = line.indexOf(':');
          final spaceIdx = line.indexOf(' ');
          if (colonIdx > 0 && spaceIdx > colonIdx) {
            final pt = line.substring(colonIdx + 1, spaceIdx);
            if (h264Payloads.contains(pt) && !line.contains('x-google-max-bitrate')) {
              output.add(
                '$line;x-google-min-bitrate=$minKbps;x-google-start-bitrate=$startKbps;x-google-max-bitrate=$maxBitrateKbps',
              );
              continue;
            }
          }
        }
      }
      output.add(line);
    }

    return output.join('\r\n');
  }
}
