import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

import '../models/astra_models.dart';

final class _AstraSourceInfoNative extends Struct {
  @Int32()
  external int kind;
  @Int32()
  external int adapterIndex;
  @Int32()
  external int outputIndex;
  @Uint64()
  external int hwnd;
  @Int32()
  external int width;
  @Int32()
  external int height;
  @Int32()
  external int isPrimary;
  @Array(128)
  external Array<Uint8> name;
}

final class _AstraStreamConfigNative extends Struct {
  @Int32()
  external int sourceKind;
  @Int32()
  external int adapterIndex;
  @Int32()
  external int outputIndex;
  @Uint64()
  external int hwnd;
  @Int32()
  external int targetWidth;
  @Int32()
  external int targetHeight;
  @Int32()
  external int targetFps;
  @Int32()
  external int bitrateKbps;
  @Int32()
  external int preferHardware;
  @Array(64)
  external Array<Uint8> ingestHost;
  @Int32()
  external int ingestPort;
  @Array(128)
  external Array<Uint8> ingestToken;
  @Int32()
  external int captureAudio;
}

final class _AstraStreamStatsNative extends Struct {
  @Int32()
  external int isRunning;
  @Int32()
  external int isHardwareAccelerated;
  @Int32()
  external int encodedWidth;
  @Int32()
  external int encodedHeight;
  @Double()
  external double currentFps;
  @Double()
  external double avgEncodeMs;
  @Double()
  external double currentBitrateKbps;
  @Uint64()
  external int framesCaptured;
  @Uint64()
  external int framesEncoded;
  @Uint64()
  external int keyframesSent;
  @Uint64()
  external int bytesSent;
  @Array(128)
  external Array<Uint8> encoderName;
  @Array(256)
  external Array<Uint8> lastError;
}

typedef _ListSourcesC = Int32 Function(Pointer<_AstraSourceInfoNative>, Int32);
typedef _ListSourcesDart = int Function(Pointer<_AstraSourceInfoNative>, int);

typedef _StartStreamC = Int32 Function(Pointer<_AstraStreamConfigNative>);
typedef _StartStreamDart = int Function(Pointer<_AstraStreamConfigNative>);

typedef _StopStreamC = Void Function();
typedef _StopStreamDart = void Function();

typedef _RequestKeyframeC = Void Function();
typedef _RequestKeyframeDart = void Function();

typedef _SetBitrateC = Void Function(Int32);
typedef _SetBitrateDart = void Function(int);

typedef _GetStatsC = Void Function(Pointer<_AstraStreamStatsNative>);
typedef _GetStatsDart = void Function(Pointer<_AstraStreamStatsNative>);

class NativeCaptureStats {
  const NativeCaptureStats({
    required this.isRunning,
    required this.isHardware,
    required this.width,
    required this.height,
    required this.fps,
    required this.avgEncodeMs,
    required this.bitrateKbps,
    required this.framesEncoded,
    required this.keyframesSent,
    required this.encoderName,
    required this.lastError,
  });

  final bool isRunning;
  final bool isHardware;
  final int width;
  final int height;
  final double fps;
  final double avgEncodeMs;
  final double bitrateKbps;
  final int framesEncoded;
  final int keyframesSent;
  final String encoderName;
  final String lastError;
}

/// Dart FFI bridge to the Windows C++20 DXGI + NVENC/MFT hardware capture engine.
class WindowsNativeCaptureBridge {
  DynamicLibrary? _lib;
  _ListSourcesDart? _listSources;
  _StartStreamDart? _startStream;
  _StopStreamDart? _stopStream;
  _RequestKeyframeDart? _requestKeyframe;
  _SetBitrateDart? _setBitrate;
  _GetStatsDart? _getStats;

  bool get isAvailable => _lib != null;

  bool tryLoad() {
    if (!Platform.isWindows) return false;
    if (_lib != null) return true;

    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final cwd = Directory.current.path;
    final candidates = [
      '$exeDir\\astracast_capture.dll',
      '$cwd\\windows\\astracast_capture.dll',
      '$cwd\\..\\native\\windows_capture\\build\\astracast_capture.dll',
      '$cwd\\..\\native\\windows_capture\\build\\Release\\astracast_capture.dll',
      '$cwd\\native\\windows_capture\\build\\astracast_capture.dll',
    ];

    for (final path in candidates) {
      if (!File(path).existsSync()) continue;
      try {
        final dl = DynamicLibrary.open(path);
        _listSources = dl.lookupFunction<_ListSourcesC, _ListSourcesDart>('astra_list_sources');
        _startStream = dl.lookupFunction<_StartStreamC, _StartStreamDart>('astra_start_stream');
        _stopStream = dl.lookupFunction<_StopStreamC, _StopStreamDart>('astra_stop_stream');
        _requestKeyframe =
            dl.lookupFunction<_RequestKeyframeC, _RequestKeyframeDart>('astra_request_keyframe');
        _setBitrate = dl.lookupFunction<_SetBitrateC, _SetBitrateDart>('astra_set_bitrate');
        _getStats = dl.lookupFunction<_GetStatsC, _GetStatsDart>('astra_get_stats');
        _lib = dl;
        return true;
      } catch (_) {
        // Try next candidate
      }
    }
    return false;
  }

  List<CaptureSourceInfo> listSources({int maxSources = 32}) {
    if (!tryLoad() || _listSources == null) return const [];
    final ptr = calloc<_AstraSourceInfoNative>(maxSources);
    try {
      final count = _listSources!(ptr, maxSources);
      final out = <CaptureSourceInfo>[];
      for (int i = 0; i < count; i++) {
        final item = (ptr + i).ref;
        out.add(CaptureSourceInfo(
          isWindow: item.kind == 1,
          adapterIndex: item.adapterIndex,
          outputIndex: item.outputIndex,
          hwnd: item.hwnd,
          width: item.width,
          height: item.height,
          isPrimary: item.isPrimary != 0,
          name: _readFixedUtf8(item.name, 128),
        ));
      }
      return out;
    } finally {
      calloc.free(ptr);
    }
  }

  bool startStream({
    required CaptureSourceInfo source,
    required QualityPreset preset,
    required String ingestHost,
    required int ingestPort,
    required String ingestToken,
    bool captureAudio = true,
  }) {
    if (!tryLoad() || _startStream == null) return false;
    final ptr = calloc<_AstraStreamConfigNative>();
    try {
      final ref = ptr.ref;
      ref.sourceKind = source.isWindow ? 1 : 0;
      ref.adapterIndex = source.adapterIndex;
      ref.outputIndex = source.outputIndex;
      ref.hwnd = source.hwnd;
      ref.targetWidth = preset.width;
      ref.targetHeight = preset.height;
      ref.targetFps = preset.fps;
      ref.bitrateKbps = preset.bitrateKbps;
      ref.preferHardware = 1;
      _writeFixedUtf8(ref.ingestHost, 64, ingestHost);
      ref.ingestPort = ingestPort;
      _writeFixedUtf8(ref.ingestToken, 128, ingestToken);
      ref.captureAudio = captureAudio ? 1 : 0;
      return _startStream!(ptr) == 0;
    } finally {
      calloc.free(ptr);
    }
  }

  void stopStream() {
    if (_stopStream != null) {
      _stopStream!();
    }
  }

  void requestKeyframe() {
    if (_requestKeyframe != null) {
      _requestKeyframe!();
    }
  }

  void setBitrateKbps(int kbps) {
    if (_setBitrate != null) {
      _setBitrate!(kbps);
    }
  }

  NativeCaptureStats? getStats() {
    if (_getStats == null) return null;
    final ptr = calloc<_AstraStreamStatsNative>();
    try {
      _getStats!(ptr);
      final s = ptr.ref;
      return NativeCaptureStats(
        isRunning: s.isRunning != 0,
        isHardware: s.isHardwareAccelerated != 0,
        width: s.encodedWidth,
        height: s.encodedHeight,
        fps: s.currentFps,
        avgEncodeMs: s.avgEncodeMs,
        bitrateKbps: s.currentBitrateKbps,
        framesEncoded: s.framesEncoded,
        keyframesSent: s.keyframesSent,
        encoderName: _readFixedUtf8(s.encoderName, 128),
        lastError: _readFixedUtf8(s.lastError, 256),
      );
    } finally {
      calloc.free(ptr);
    }
  }

  static String _readFixedUtf8(Array<Uint8> arr, int maxLen) {
    final bytes = <int>[];
    for (int i = 0; i < maxLen; i++) {
      final b = arr[i];
      if (b == 0) break;
      bytes.add(b);
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  static void _writeFixedUtf8(Array<Uint8> arr, int maxLen, String value) {
    final bytes = utf8.encode(value);
    final count = bytes.length < maxLen - 1 ? bytes.length : maxLen - 1;
    for (int i = 0; i < count; i++) {
      arr[i] = bytes[i];
    }
    arr[count] = 0;
  }
}
