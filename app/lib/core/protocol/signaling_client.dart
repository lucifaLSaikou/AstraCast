import 'dart:async';
import 'dart:convert';
import 'package:web_socket_channel/web_socket_channel.dart';

class SignalingMessage {
  const SignalingMessage({
    required this.type,
    this.requestId = '',
    this.payload,
  });

  final String type;
  final String requestId;
  final dynamic payload;
}

/// WebSocket JSON envelope signaling client for `astracast-core`.
class SignalingClient {
  WebSocketChannel? _channel;
  StreamSubscription? _sub;
  Timer? _pingTimer;
  int _reqCounter = 0;
  int _rttMs = 0;

  final _messageCtrl = StreamController<SignalingMessage>.broadcast();
  final _connectedCtrl = StreamController<bool>.broadcast();
  final _pending = <String, Completer<SignalingMessage>>{};

  Stream<SignalingMessage> get messages => _messageCtrl.stream;
  Stream<bool> get connectionChanges => _connectedCtrl.stream;
  bool get isConnected => _channel != null;
  int get rttMs => _rttMs;

  static Uri buildWsUri(String rawServerAddress) {
    var addr = rawServerAddress.trim();
    if (addr.isEmpty) {
      return Uri.parse('ws://127.0.0.1:7788/ws');
    }
    if (addr.startsWith('ws://') || addr.startsWith('wss://')) {
      final parsed = Uri.parse(addr);
      if (parsed.path.isEmpty || parsed.path == '/') {
        return parsed.replace(path: '/ws');
      }
      return parsed;
    }
    if (addr.startsWith('http://')) {
      addr = 'ws://${addr.substring(7)}';
    } else if (addr.startsWith('https://')) {
      addr = 'wss://${addr.substring(8)}';
    } else {
      addr = 'ws://$addr';
    }
    final parsed = Uri.parse(addr);
    final port = parsed.hasPort ? parsed.port : 7788;
    final path = (parsed.path.isEmpty || parsed.path == '/') ? '/ws' : parsed.path;
    return parsed.replace(port: port, path: path);
  }

  Future<SignalingMessage> connect(String serverAddress) async {
    await disconnect();
    final uri = buildWsUri(serverAddress);
    final channel = WebSocketChannel.connect(uri);
    await channel.ready.timeout(const Duration(seconds: 6));

    _channel = channel;
    final welcomeCompleter = Completer<SignalingMessage>();

    _sub = channel.stream.listen(
      (raw) {
        if (raw is! String) return;
        try {
          final map = jsonDecode(raw) as Map<String, dynamic>;
          final msg = SignalingMessage(
            type: map['type'] as String? ?? '',
            requestId: map['requestId'] as String? ?? '',
            payload: map['payload'],
          );

          if (msg.type == 'welcome' && !welcomeCompleter.isCompleted) {
            welcomeCompleter.complete(msg);
          }

          if (msg.type == 'pong' && msg.payload is Map<String, dynamic>) {
            final clientTs = (msg.payload['clientTsMs'] as num?)?.toInt() ?? 0;
            if (clientTs > 0) {
              _rttMs = (DateTime.now().millisecondsSinceEpoch - clientTs).clamp(1, 9999);
            }
          }

          if (msg.requestId.isNotEmpty && _pending.containsKey(msg.requestId)) {
            final c = _pending.remove(msg.requestId)!;
            if (!c.isCompleted) {
              if (msg.type == 'error') {
                final errMsg = (msg.payload is Map)
                    ? (msg.payload['message']?.toString() ?? '请求失败')
                    : '请求失败';
                c.completeError(Exception(errMsg));
              } else {
                c.complete(msg);
              }
            }
          }

          _messageCtrl.add(msg);
        } catch (_) {
          // Ignore malformed frame
        }
      },
      onDone: () => _handleDrop(),
      onError: (_) => _handleDrop(),
    );

    _connectedCtrl.add(true);
    _pingTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      send('ping', {'clientTsMs': DateTime.now().millisecondsSinceEpoch});
    });

    return welcomeCompleter.future.timeout(const Duration(seconds: 5));
  }

  void send(String type, [Map<String, dynamic>? payload, String? requestId]) {
    final ch = _channel;
    if (ch == null) return;
    final envelope = <String, dynamic>{
      'type': type,
      if (requestId != null && requestId.isNotEmpty) 'requestId': requestId,
      'payload': ?payload,
    };
    try {
      ch.sink.add(jsonEncode(envelope));
    } catch (_) {
      // Ignore send on closed socket
    }
  }

  Future<SignalingMessage> request(
    String type, [
    Map<String, dynamic>? payload,
    Duration timeout = const Duration(seconds: 8),
  ]) {
    final reqId = 'req_${++_reqCounter}';
    final completer = Completer<SignalingMessage>();
    _pending[reqId] = completer;
    send(type, payload, reqId);
    return completer.future.timeout(
      timeout,
      onTimeout: () {
        _pending.remove(reqId);
        throw TimeoutException('信令请求超时: $type');
      },
    );
  }

  void _handleDrop() {
    _pingTimer?.cancel();
    _pingTimer = null;
    _channel = null;
    for (final c in _pending.values) {
      if (!c.isCompleted) {
        c.completeError(Exception('连接已断开'));
      }
    }
    _pending.clear();
    if (!_connectedCtrl.isClosed) {
      _connectedCtrl.add(false);
    }
  }

  Future<void> disconnect() async {
    _pingTimer?.cancel();
    _pingTimer = null;
    await _sub?.cancel();
    _sub = null;
    final ch = _channel;
    _channel = null;
    if (ch != null) {
      try {
        await ch.sink.close();
      } catch (_) {}
    }
    for (final c in _pending.values) {
      if (!c.isCompleted) {
        c.completeError(Exception('已主动断开连接'));
      }
    }
    _pending.clear();
    if (!_connectedCtrl.isClosed) {
      _connectedCtrl.add(false);
    }
  }

  Future<void> dispose() async {
    await disconnect();
    await _messageCtrl.close();
    await _connectedCtrl.close();
  }
}
