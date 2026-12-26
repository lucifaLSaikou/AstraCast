import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/astra_models.dart';

class EdgePushReady {
  const EdgePushReady({
    required this.ingestAddr,
    required this.ingestToken,
    required this.offerSdp,
  });

  final String ingestAddr;
  final String ingestToken;
  final String offerSdp;
}

/// Manages a local `astracast-core.exe --mode=edge-push` helper process that
/// bridges Annex-B H.264 frames from Windows C++20 DXGI+NVENC (`astracast_capture.dll`)
/// into a standard WebRTC H.264 publisher PeerConnection for ANY remote SFU server.
class EdgePushBridge {
  Process? _proc;
  bool _running = false;

  void Function(Map<String, dynamic> candidate)? onIceCandidate;
  void Function(String state)? onState;
  void Function(String message)? onError;

  bool get isRunning => _running;

  Future<EdgePushReady> start({
    required String coreBinaryPath,
    required List<IceServerEntry> iceServers,
    bool hasAudio = true,
  }) async {
    await stop();

    final proc = await Process.start(
      coreBinaryPath,
      ['--mode=edge-push'],
      runInShell: false,
    );
    _proc = proc;
    _running = true;

    final readyCompleter = Completer<EdgePushReady>();

    proc.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
      if (line.trim().isEmpty) return;
      try {
        final map = jsonDecode(line) as Map<String, dynamic>;
        final ev = map['event'] as String? ?? '';
        switch (ev) {
          case 'ready':
            if (!readyCompleter.isCompleted) {
              readyCompleter.complete(EdgePushReady(
                ingestAddr: map['ingestAddr'] as String? ?? '',
                ingestToken: map['ingestToken'] as String? ?? '',
                offerSdp: map['offerSdp'] as String? ?? '',
              ));
            }
            break;
          case 'ice':
            final cand = map['candidate'];
            if (cand is Map<String, dynamic>) {
              onIceCandidate?.call(cand);
            }
            break;
          case 'state':
            final st = map['state'] as String? ?? '';
            onState?.call(st);
            break;
          case 'error':
            final msg = map['message'] as String? ?? 'edge-push error';
            if (!readyCompleter.isCompleted) {
              readyCompleter.completeError(Exception(msg));
            } else {
              onError?.call(msg);
            }
            break;
        }
      } catch (_) {}
    });

    proc.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((_) {});

    proc.exitCode.then((code) {
      _running = false;
      _proc = null;
      if (!readyCompleter.isCompleted) {
        readyCompleter.completeError(Exception('edge-push 进程意外退出 (code=$code)'));
      }
    });

    _sendJson({
      'cmd': 'start',
      'hasAudio': hasAudio,
      'iceServers': iceServers.map((e) => e.toRtcMap()).toList(),
    });

    return readyCompleter.future.timeout(
      const Duration(seconds: 8),
      onTimeout: () {
        unawaited(stop());
        throw TimeoutException('启动 Windows 硬件推流桥接超时');
      },
    );
  }

  void setRemoteAnswer(String sdp) {
    _sendJson({'cmd': 'answer', 'sdp': sdp});
  }

  void addIceCandidate(Map<String, dynamic> candidate) {
    _sendJson({'cmd': 'ice', 'candidate': candidate});
  }

  void requestKeyframe() {
    _sendJson({'cmd': 'keyframe'});
  }

  void _sendJson(Map<String, dynamic> obj) {
    final p = _proc;
    if (p == null) return;
    try {
      p.stdin.writeln(jsonEncode(obj));
    } catch (_) {}
  }

  Future<void> stop() async {
    final p = _proc;
    _proc = null;
    _running = false;
    if (p != null) {
      try {
        p.stdin.writeln(jsonEncode({'cmd': 'stop'}));
        await p.stdin.flush();
      } catch (_) {}
      p.kill();
      try {
        await p.exitCode.timeout(const Duration(seconds: 2));
      } catch (_) {}
    }
  }
}
