import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:astracast/core/native_bridge/ios_broadcast_config_server.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('IosBroadcastConfigServer serves non-chunked raw JSON on loopback for POSIX iOS client', () async {
    final srv = IosBroadcastConfigServer();
    final fetched = Completer<void>();

    await srv.start(
      host: '10.147.20.5',
      port: 7789,
      token: 'abcdef0123456789abcdef0123456789',
      width: 1920,
      height: 1080,
      fps: 60,
      bitrateKbps: 8000,
      listenPort: 0,
      onFetched: () {
        if (!fetched.isCompleted) fetched.complete();
      },
    );

    expect(srv.isRunning, isTrue);
    expect(srv.boundPort, greaterThan(0));

    // Test with a RAW TCP socket just like SampleHandler.swift uses on iOS!
    final sock = await Socket.connect('127.0.0.1', srv.boundPort);
    try {
      sock.write('GET /config HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n');
      await sock.flush();
      final bytes = await sock.fold<List<int>>(<int>[], (acc, chunk) => acc..addAll(chunk));
      final raw = utf8.decode(bytes);
      final sepIdx = raw.indexOf('\r\n\r\n');
      expect(sepIdx, greaterThan(0));

      final headers = raw.substring(0, sepIdx).toLowerCase();
      expect(headers.contains('transfer-encoding: chunked'), isFalse);
      expect(headers.contains('content-length:'), isTrue);

      final rawBody = raw.substring(sepIdx + 4);
      expect(rawBody.startsWith('{'), isTrue);
      expect(rawBody.endsWith('}'), isTrue);

      final decoded = jsonDecode(rawBody) as Map<String, dynamic>;
      expect(decoded['host'], '10.147.20.5');
      expect(decoded['port'], 7789);
      expect(decoded['token'], 'abcdef0123456789abcdef0123456789');
      expect(decoded['width'], 1920);
      expect(decoded['height'], 1080);
      expect(decoded['fps'], 60);
      expect(decoded['bitrateKbps'], 8000);

      await fetched.future.timeout(const Duration(seconds: 2));
      expect(fetched.isCompleted, isTrue);
    } finally {
      sock.destroy();
      await srv.stop();
    }

    expect(srv.isRunning, isFalse);
  });
}
