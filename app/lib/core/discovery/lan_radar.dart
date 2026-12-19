import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/astra_models.dart';

/// Listens on LAN UDP port 47777 for AstraCast Host beacons (Starfield Radar).
class LanRadarService {
  static const int defaultDiscoveryPort = 47777;
  static const int _expireAfterMs = 7000;

  RawDatagramSocket? _socket;
  Timer? _pruneTimer;
  final _beacons = <String, DiscoveryBeacon>{};
  final _ctrl = StreamController<List<DiscoveryBeacon>>.broadcast();

  Stream<List<DiscoveryBeacon>> get roomsStream => _ctrl.stream;
  List<DiscoveryBeacon> get currentRooms => _sortedList();

  Future<void> start({int port = defaultDiscoveryPort}) async {
    if (_socket != null) return;
    try {
      _socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        port,
        reuseAddress: true,
        reusePort: false,
      );
      _socket!.broadcastEnabled = true;
      _socket!.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = _socket?.receive();
        if (dg == null) return;
        try {
          final text = utf8.decode(dg.data);
          final map = jsonDecode(text);
          if (map is! Map<String, dynamic>) return;
          if (map['service'] != 'astracast') return;
          final beacon = DiscoveryBeacon.fromJson(map, dg.address.address);
          if (beacon.roomCode.isEmpty) return;
          final key = '${beacon.hostIp}:${beacon.wsPort}/${beacon.roomCode}';
          _beacons[key] = beacon;
          _emit();
        } catch (_) {
          // Ignore unrelated UDP packet
        }
      });

      _pruneTimer = Timer.periodic(const Duration(seconds: 2), (_) {
        final now = DateTime.now().millisecondsSinceEpoch;
        final before = _beacons.length;
        _beacons.removeWhere((_, b) => now - b.lastSeenMs > _expireAfterMs);
        if (_beacons.length != before) {
          _emit();
        }
      });
    } catch (_) {
      // Non-fatal: e.g. port busy by another local instance; manual IP/code still works.
    }
  }

  List<DiscoveryBeacon> _sortedList() {
    final list = _beacons.values.toList();
    list.sort((a, b) => b.streamingCount.compareTo(a.streamingCount));
    return list;
  }

  void _emit() {
    if (!_ctrl.isClosed) {
      _ctrl.add(_sortedList());
    }
  }

  Future<void> stop() async {
    _pruneTimer?.cancel();
    _pruneTimer = null;
    _socket?.close();
    _socket = null;
    _beacons.clear();
  }

  Future<void> dispose() async {
    await stop();
    await _ctrl.close();
  }
}
