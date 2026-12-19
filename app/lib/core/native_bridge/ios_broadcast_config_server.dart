import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Lightweight loopback HTTP server (`127.0.0.1:47891`) used to pass one-time
/// stream ingest config to `AstraBroadcastExtension.appex` without App Groups.
///
/// Works on Free Apple ID sideloaded IPAs because loopback TCP requires zero
/// `com.apple.security.application-groups` entitlement.
class IosBroadcastConfigServer {
  static const int defaultPort = 47891;

  HttpServer? _server;
  String _payloadJson = '';
  VoidCallback? _onFetched;

  bool get isRunning => _server != null;
  int get boundPort => _server?.port ?? 0;

  Future<void> start({
    required String host,
    required int port,
    required String token,
    required int width,
    required int height,
    required int fps,
    required int bitrateKbps,
    int listenPort = defaultPort,
    VoidCallback? onFetched,
  }) async {
    await stop();

    _onFetched = onFetched;
    _payloadJson = jsonEncode({
      'host': host,
      'port': port,
      'token': token,
      'width': width,
      'height': height,
      'fps': fps,
      'bitrateKbps': bitrateKbps,
    });

    final srv = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      listenPort,
      shared: true,
    );
    _server = srv;

    srv.listen((HttpRequest req) async {
      try {
        if (req.uri.path == '/config') {
          _onFetched?.call();
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write(_payloadJson);
          await req.response.close();
        } else {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        }
      } catch (_) {}
    });
  }

  Future<void> stop() async {
    final srv = _server;
    _server = null;
    _payloadJson = '';
    _onFetched = null;
    if (srv != null) {
      try {
        await srv.close(force: true);
      } catch (_) {}
    }
  }
}

typedef VoidCallback = void Function();
