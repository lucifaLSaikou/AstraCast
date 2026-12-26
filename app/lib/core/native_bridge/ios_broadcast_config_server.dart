import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Lightweight loopback HTTP server (`127.0.0.1:47891`) used to pass one-time
/// stream ingest config to `AstraBroadcastExtension.appex` without App Groups.
///
/// Explicitly disables HTTP/1.1 chunked transfer encoding and sends an exact
/// `Content-Length` body so the extension's minimal POSIX socket client reads
/// clean raw JSON with zero HTTP framing overhead.
class IosBroadcastConfigServer {
  static const int defaultPort = 47891;

  HttpServer? _server;
  List<int> _payloadBytes = const [];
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
    bool captureAudio = true,
    int listenPort = defaultPort,
    VoidCallback? onFetched,
  }) async {
    await stop();

    _onFetched = onFetched;
    final payloadJson = jsonEncode({
      'host': host,
      'port': port,
      'token': token,
      'width': width,
      'height': height,
      'fps': fps,
      'bitrateKbps': bitrateKbps,
      'captureAudio': captureAudio,
    });
    _payloadBytes = utf8.encode(payloadJson);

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
          req.response.headers.chunkedTransferEncoding = false;
          req.response.contentLength = _payloadBytes.length;
          req.response.headers.contentType = ContentType.json;
          req.response.add(_payloadBytes);
          await req.response.close();
        } else {
          req.response.statusCode = HttpStatus.notFound;
          req.response.headers.chunkedTransferEncoding = false;
          req.response.contentLength = 0;
          await req.response.close();
        }
      } catch (_) {}
    });
  }

  Future<void> stop() async {
    final srv = _server;
    _server = null;
    _payloadBytes = const [];
    _onFetched = null;
    if (srv != null) {
      try {
        await srv.close(force: true);
      } catch (_) {}
    }
  }
}

typedef VoidCallback = void Function();
