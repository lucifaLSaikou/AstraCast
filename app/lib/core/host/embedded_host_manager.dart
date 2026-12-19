import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Manages the embedded `astracast-core.exe` SFU & Signaling server on Windows Host mode.
class EmbeddedHostManager {
  Process? _process;
  int _port = 7788;
  bool _running = false;
  final List<String> _logs = [];

  bool get isRunning => _running;
  int get port => _port;
  List<String> get logs => List.unmodifiable(_logs);

  /// Searches candidate locations for the compiled `astracast-core.exe` binary.
  String? resolveCoreBinaryPath() {
    if (!Platform.isWindows) return null;
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final cwd = Directory.current.path;

    final candidates = [
      '$exeDir\\astracast-core.exe',
      '$cwd\\windows\\astracast-core.exe',
      '$cwd\\..\\server\\bin\\astracast-core.exe',
      '$cwd\\server\\bin\\astracast-core.exe',
    ];
    for (final path in candidates) {
      final f = File(path);
      if (f.existsSync()) return f.absolute.path;
    }
    return null;
  }

  Future<int> startHost({int preferredPort = 7788}) async {
    if (_running && _process != null) return _port;

    final binPath = resolveCoreBinaryPath();
    if (binPath == null) {
      throw Exception(
        '未找到 astracast-core.exe 内嵌主机核心。请先编译 server/bin/astracast-core.exe 或连接外部中继服务器。',
      );
    }

    // Try preferredPort first; if busy, fall back to ephemeral port :0.
    try {
      return await _spawnOnPort(binPath, preferredPort);
    } catch (_) {
      return await _spawnOnPort(binPath, 0);
    }
  }

  Future<int> _spawnOnPort(String binPath, int requestedPort) async {
    final proc = await Process.start(
      binPath,
      [
        '--mode=host',
        '--addr=:$requestedPort',
        '--native-ingest=true',
      ],
      runInShell: false,
    );

    final readyCompleter = Completer<int>();
    _process = proc;

    void handleLine(String line) {
      _logs.add(line);
      if (_logs.length > 100) _logs.removeAt(0);
      if (line.startsWith('ASTRACAST_READY')) {
        final m = RegExp(r'port=(\d+)').firstMatch(line);
        final p = m != null ? int.tryParse(m.group(1)!) : null;
        if (p != null && !readyCompleter.isCompleted) {
          readyCompleter.complete(p);
        }
      }
    }

    proc.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(handleLine);
    proc.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(handleLine);

    proc.exitCode.then((code) {
      _running = false;
      _process = null;
      if (!readyCompleter.isCompleted) {
        readyCompleter.completeError(
          Exception('astracast-core 进程提前退出 (code=$code)'),
        );
      }
    });

    final boundPort = await readyCompleter.future.timeout(
      const Duration(seconds: 5),
      onTimeout: () {
        proc.kill();
        throw TimeoutException('启动本地主机引擎超时');
      },
    );

    _port = boundPort;
    _running = true;
    return boundPort;
  }

  Future<void> stopHost() async {
    final p = _process;
    _process = null;
    _running = false;
    if (p != null) {
      p.kill();
      try {
        await p.exitCode.timeout(const Duration(seconds: 2));
      } catch (_) {}
    }
  }
}
