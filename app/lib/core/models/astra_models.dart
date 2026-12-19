enum QualityPreset {
  ultra(
    id: 'ultra',
    title: '超新星极致',
    subtitle: '1080p · 60fps · 12 Mbps',
    description: '局域网 / 高速宽带游戏与影视首选，接近无损丝滑',
    width: 1920,
    height: 1080,
    fps: 60,
    bitrateKbps: 12000,
  ),
  high(
    id: 'high',
    title: '星光高清',
    subtitle: '1080p · 60fps · 8 Mbps',
    description: '默认均衡推荐，跨网多人观看兼顾清晰与低延迟',
    width: 1920,
    height: 1080,
    fps: 60,
    bitrateKbps: 8000,
  ),
  sharp(
    id: 'sharp',
    title: '星云锐利',
    subtitle: '1080p · 30fps · 5 Mbps',
    description: '代码评审、文档与设计稿演示，文字极清省带宽',
    width: 1920,
    height: 1080,
    fps: 30,
    bitrateKbps: 5000,
  ),
  fluid(
    id: 'fluid',
    title: '量子流畅',
    subtitle: '720p · 60fps · 3.5 Mbps',
    description: '移动 4G / 弱网环境下优先保 60 帧不卡顿',
    width: 1280,
    height: 720,
    fps: 60,
    bitrateKbps: 3500,
  );

  const QualityPreset({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.description,
    required this.width,
    required this.height,
    required this.fps,
    required this.bitrateKbps,
  });

  final String id;
  final String title;
  final String subtitle;
  final String description;
  final int width;
  final int height;
  final int fps;
  final int bitrateKbps;

  static QualityPreset fromId(String? id) {
    for (final p in QualityPreset.values) {
      if (p.id == id) return p;
    }
    return QualityPreset.ultra;
  }
}

class IceServerEntry {
  const IceServerEntry({
    required this.urls,
    this.username,
    this.credential,
  });

  final List<String> urls;
  final String? username;
  final String? credential;

  factory IceServerEntry.fromJson(Map<String, dynamic> json) {
    final rawUrls = json['urls'];
    final urls = rawUrls is List
        ? rawUrls.map((e) => e.toString()).toList()
        : <String>[];
    return IceServerEntry(
      urls: urls,
      username: json['username'] as String?,
      credential: json['credential'] as String?,
    );
  }

  Map<String, dynamic> toRtcMap() {
    final m = <String, dynamic>{'urls': urls};
    if (username != null && username!.isNotEmpty) {
      m['username'] = username;
    }
    if (credential != null && credential!.isNotEmpty) {
      m['credential'] = credential;
    }
    return m;
  }
}

class MemberInfo {
  const MemberInfo({
    required this.peerId,
    required this.displayName,
    required this.platform,
    required this.isHost,
    required this.joinedAtMs,
  });

  final String peerId;
  final String displayName;
  final String platform;
  final bool isHost;
  final int joinedAtMs;

  factory MemberInfo.fromJson(Map<String, dynamic> json) {
    return MemberInfo(
      peerId: json['peerId'] as String? ?? '',
      displayName: json['displayName'] as String? ?? '星航员',
      platform: json['platform'] as String? ?? 'windows',
      isHost: json['isHost'] as bool? ?? false,
      joinedAtMs: (json['joinedAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

class StreamInfo {
  const StreamInfo({
    required this.streamId,
    required this.publisherId,
    required this.publisherName,
    required this.publisherPlatform,
    required this.title,
    required this.sourceType,
    required this.width,
    required this.height,
    required this.fps,
    required this.maxBitrateKbps,
    required this.codec,
    required this.encoderName,
    required this.mode,
    required this.viewerCount,
  });

  final String streamId;
  final String publisherId;
  final String publisherName;
  final String publisherPlatform;
  final String title;
  final String sourceType;
  final int width;
  final int height;
  final int fps;
  final int maxBitrateKbps;
  final String codec;
  final String encoderName;
  final String mode;
  final int viewerCount;

  factory StreamInfo.fromJson(Map<String, dynamic> json) {
    return StreamInfo(
      streamId: json['streamId'] as String? ?? '',
      publisherId: json['publisherId'] as String? ?? '',
      publisherName: json['publisherName'] as String? ?? '',
      publisherPlatform: json['publisherPlatform'] as String? ?? 'windows',
      title: json['title'] as String? ?? '屏幕共享',
      sourceType: json['sourceType'] as String? ?? 'screen',
      width: (json['width'] as num?)?.toInt() ?? 1920,
      height: (json['height'] as num?)?.toInt() ?? 1080,
      fps: (json['fps'] as num?)?.toInt() ?? 60,
      maxBitrateKbps: (json['maxBitrateKbps'] as num?)?.toInt() ?? 10000,
      codec: json['codec'] as String? ?? 'H264',
      encoderName: json['encoderName'] as String? ?? '',
      mode: json['mode'] as String? ?? 'webrtc',
      viewerCount: (json['viewerCount'] as num?)?.toInt() ?? 0,
    );
  }
}

class RoomSnapshot {
  const RoomSnapshot({
    required this.roomId,
    required this.roomCode,
    required this.roomName,
    required this.hostPeerId,
    required this.hasPassword,
    required this.members,
    required this.streams,
  });

  final String roomId;
  final String roomCode;
  final String roomName;
  final String hostPeerId;
  final bool hasPassword;
  final List<MemberInfo> members;
  final List<StreamInfo> streams;

  factory RoomSnapshot.fromJson(Map<String, dynamic> json) {
    final rawMembers = json['members'] as List? ?? const [];
    final rawStreams = json['streams'] as List? ?? const [];
    return RoomSnapshot(
      roomId: json['roomId'] as String? ?? '',
      roomCode: json['roomCode'] as String? ?? '',
      roomName: json['roomName'] as String? ?? '星穹观测站',
      hostPeerId: json['hostPeerId'] as String? ?? '',
      hasPassword: json['hasPassword'] as bool? ?? false,
      members: rawMembers
          .whereType<Map<String, dynamic>>()
          .map(MemberInfo.fromJson)
          .toList(),
      streams: rawStreams
          .whereType<Map<String, dynamic>>()
          .map(StreamInfo.fromJson)
          .toList(),
    );
  }
}

class DiscoveryBeacon {
  const DiscoveryBeacon({
    required this.roomCode,
    required this.roomName,
    required this.hostName,
    required this.hostIp,
    required this.wsPort,
    required this.hasPassword,
    required this.memberCount,
    required this.streamingCount,
    required this.lastSeenMs,
  });

  final String roomCode;
  final String roomName;
  final String hostName;
  final String hostIp;
  final int wsPort;
  final bool hasPassword;
  final int memberCount;
  final int streamingCount;
  final int lastSeenMs;

  String get serverAddress => '$hostIp:$wsPort';

  factory DiscoveryBeacon.fromJson(Map<String, dynamic> json, String senderIp) {
    final reportedIp = json['hostIp'] as String?;
    return DiscoveryBeacon(
      roomCode: json['roomCode'] as String? ?? '',
      roomName: json['roomName'] as String? ?? '星域房间',
      hostName: json['hostName'] as String? ?? 'AstraHost',
      hostIp: (reportedIp != null && reportedIp.isNotEmpty) ? reportedIp : senderIp,
      wsPort: (json['wsPort'] as num?)?.toInt() ?? 7788,
      hasPassword: json['hasPassword'] as bool? ?? false,
      memberCount: (json['memberCount'] as num?)?.toInt() ?? 1,
      streamingCount: (json['streamingCount'] as num?)?.toInt() ?? 0,
      lastSeenMs: DateTime.now().millisecondsSinceEpoch,
    );
  }
}

class CaptureSourceInfo {
  const CaptureSourceInfo({
    required this.isWindow,
    required this.adapterIndex,
    required this.outputIndex,
    required this.hwnd,
    required this.width,
    required this.height,
    required this.isPrimary,
    required this.name,
  });

  final bool isWindow;
  final int adapterIndex;
  final int outputIndex;
  final int hwnd;
  final int width;
  final int height;
  final bool isPrimary;
  final String name;
}

class StreamTelemetry {
  const StreamTelemetry({
    this.width = 0,
    this.height = 0,
    this.fps = 0,
    this.bitrateKbps = 0,
    this.rttMs = 0,
    this.encodeMs = 0,
    this.packetsLost = 0,
    this.codec = 'H264',
    this.encoderName = '',
    this.isHardware = false,
  });

  final int width;
  final int height;
  final double fps;
  final double bitrateKbps;
  final int rttMs;
  final double encodeMs;
  final int packetsLost;
  final String codec;
  final String encoderName;
  final bool isHardware;

  String get resolutionLabel =>
      (width > 0 && height > 0) ? '${width}x$height' : '--';
}

/// Parsed invite URI like `astra://192.168.1.10:7788/A7K2P9`
class ParsedInviteLink {
  const ParsedInviteLink({
    required this.serverAddress,
    required this.roomCode,
  });

  final String serverAddress;
  final String roomCode;

  static ParsedInviteLink? tryParse(String raw) {
    final trimmed = raw.trim();
    if (!trimmed.toLowerCase().startsWith('astra://')) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.isEmpty) return null;
    final port = uri.hasPort ? uri.port : 7788;
    final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segs.isEmpty) return null;
    return ParsedInviteLink(
      serverAddress: '${uri.host}:$port',
      roomCode: segs.first.toUpperCase(),
    );
  }
}
