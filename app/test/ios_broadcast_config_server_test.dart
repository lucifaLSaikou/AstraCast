import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:astracast/core/native_bridge/ios_broadcast_config_server.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('IosBroadcastConfigServer serves JSON config on loopback and notifies callback', () async {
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

    final client = HttpClient();
    try {
      final req = await client.get('127.0.0.1', srv.boundPort, '/config');
      final resp = await req.close();
      expect(resp.statusCode, HttpStatus.ok);
      final body = await resp.transform(utf8.decoder).join();
      final decoded = jsonDecode(body) as Map<String, dynamic>;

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
      client.close(force: true);
      await srv.stop();
    }

    expect(srv.isRunning, isFalse);
  });
}
