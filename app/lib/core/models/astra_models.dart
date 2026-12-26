enum QualityPreset {
  ultra(
    id: 'ultra',
    title: '超新星极致',
    subtitle: '1080p · 60fps · 12M',
    description: '局域网直连 / ≥20M 高速宽带游戏影视首选',
    width: 1920,
    height: 1080,
    fps: 60,
    bitrateKbps: 12000,
  ),
  high(
    id: 'high',
    title: '星光高清',
    subtitle: '1080p · 60fps · 6M',
    description: '高带宽跨网多人观看，兼顾清晰度与帧率',
    width: 1920,
    height: 1080,
    fps: 60,
    bitrateKbps: 6000,
  ),
  relaySmooth(
    id: 'relay_smooth',
    title: '云端丝滑',
    subtitle: '1080p · 30fps · 3.2M',
    description: '专为 5M 轻量云服务器优化，清晰低延迟不卡顿',
    width: 1920,
    height: 1080,
    fps: 30,
    bitrateKbps: 3200,
  ),
  fluid(
    id: 'fluid',
    title: '量子流畅',
    subtitle: '720p · 60fps · 2.5M',
    description: '手机投屏 / 5M 云服务器高帧率流畅首选',
    width: 1280,
    height: 720,
    fps: 60,
    bitrateKbps: 2500,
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
    this.hasAudio = false,
    this.audioCodec = '',
    this.syncDelayMs = 0,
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
  final bool hasAudio;
  final String audioCodec;
  final int syncDelayMs;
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
      hasAudio: json['hasAudio'] as bool? ?? false,
      audioCodec: json['audioCodec'] as String? ?? '',
      syncDelayMs: (json['syncDelayMs'] as num?)?.toInt() ?? 0,
      viewerCount: (json['viewerCount'] as num?)?.toInt() ?? 0,
    );
  }
}

class DuelSongInfo {
  const DuelSongInfo({
    this.chartId = '',
    this.chartType = '',
    required this.title,
    this.artist = '',
    this.difficulty = '',
    this.level = '',
    this.levels = const {},
    this.charters = const {},
    this.charter = '',
    this.bpm = '',
    this.coverUrl = '',
    this.detectedBy = '',
  });

  final String chartId;
  final String chartType;
  final String title;
  final String artist;
  final String difficulty;
  final String level;
  final Map<String, String> levels;
  final Map<String, String> charters;
  final String charter;
  final String bpm;
  final String coverUrl;
  final String detectedBy;

  factory DuelSongInfo.fromJson(Map<String, dynamic> json) {
    final rawLevels = json['levels'] as Map? ?? const {};
    final levelMap = <String, String>{};
    rawLevels.forEach((k, v) => levelMap[k.toString()] = v.toString());
    final rawCharters = json['charters'] as Map? ?? const {};
    final charterMap = <String, String>{};
    rawCharters.forEach((k, v) => charterMap[k.toString()] = v.toString());
    return DuelSongInfo(
      chartId: json['chartId'] as String? ?? '',
      chartType: json['chartType'] as String? ?? '',
      title: json['title'] as String? ?? '',
      artist: json['artist'] as String? ?? '',
      difficulty: json['difficulty'] as String? ?? '',
      level: json['level'] as String? ?? '',
      levels: levelMap,
      charters: charterMap,
      charter: json['charter'] as String? ?? '',
      bpm: json['bpm'] as String? ?? '',
      coverUrl: json['coverUrl'] as String? ?? '',
      detectedBy: json['detectedBy'] as String? ?? '',
    );
  }
}

class DuelPlayerLive {
  const DuelPlayerLive({
    required this.streamId,
    required this.playerName,
    required this.rate,
    required this.deltaFrom101,
    this.delayMs = 0,
    this.difficulty = '',
    this.level = '',
    this.chartType = '',
    this.screenState = '',
    this.streamStatus = '',
  });

  final String streamId;
  final String playerName;
  final double rate;
  final double deltaFrom101;
  final int delayMs;
  final String difficulty;
  final String level;
  final String chartType;
  final String screenState;
  final String streamStatus;

  factory DuelPlayerLive.fromJson(Map<String, dynamic> json) {
    return DuelPlayerLive(
      streamId: json['streamId'] as String? ?? '',
      playerName: json['playerName'] as String? ?? '',
      rate: (json['rate'] as num?)?.toDouble() ?? 101.0,
      deltaFrom101: (json['deltaFrom101'] as num?)?.toDouble() ?? 0.0,
      delayMs: (json['delayMs'] as num?)?.toInt() ?? 0,
      difficulty: json['difficulty'] as String? ?? '',
      level: json['level'] as String? ?? '',
      chartType: json['chartType'] as String? ?? '',
      screenState: json['screenState'] as String? ?? '',
      streamStatus: json['streamStatus'] as String? ?? '',
    );
  }
}

class DuelStageNotice {
  const DuelStageNotice({
    this.noticeId = '',
    required this.stage,
    required this.title,
    required this.body,
    this.targetPeerId = '',
    this.targetStreamId = '',
    this.roundNumber = 0,
    this.timestampMs = 0,
  });

  final String noticeId;
  final String stage; // READY_TO_START | PLAYER_SETTLED | RESULTS_READY | NEXT_ROUND_READY | STREAM_STALLED
  final String title;
  final String body;
  final String targetPeerId;
  final String targetStreamId;
  final int roundNumber;
  final int timestampMs;

  factory DuelStageNotice.fromJson(Map<String, dynamic> json) {
    return DuelStageNotice(
      noticeId: json['noticeId'] as String? ?? '',
      stage: (json['stage'] as String? ?? '').toUpperCase(),
      title: json['title'] as String? ?? '',
      body: json['body'] as String? ?? '',
      targetPeerId: json['targetPeerId'] as String? ?? '',
      targetStreamId: json['targetStreamId'] as String? ?? '',
      roundNumber: (json['roundNumber'] as num?)?.toInt() ?? 0,
      timestampMs: (json['timestampMs'] as num?)?.toInt() ?? 0,
    );
  }
}

class DuelPlayerResult {
  const DuelPlayerResult({
    required this.streamId,
    required this.playerName,
    this.difficulty = '',
    this.level = '',
    required this.achievement,
    required this.rank,
    this.critical = 0,
    this.perfect = 0,
    this.great = 0,
    this.good = 0,
    this.miss = 0,
    this.early = 0,
    this.late = 0,
    this.dxScore = 0,
    this.comboBadge = '',
  });

  final String streamId;
  final String playerName;
  final String difficulty;
  final String level;
  final double achievement;
  final String rank;
  final int critical;
  final int perfect;
  final int great;
  final int good;
  final int miss;
  final int early;
  final int late;
  final int dxScore;
  final String comboBadge;

  factory DuelPlayerResult.fromJson(Map<String, dynamic> json) {
    return DuelPlayerResult(
      streamId: json['streamId'] as String? ?? '',
      playerName: json['playerName'] as String? ?? '',
      difficulty: json['difficulty'] as String? ?? '',
      level: json['level'] as String? ?? '',
      achievement: (json['achievement'] as num?)?.toDouble() ?? 0.0,
      rank: json['rank'] as String? ?? '',
      critical: (json['critical'] as num?)?.toInt() ?? 0,
      perfect: (json['perfect'] as num?)?.toInt() ?? 0,
      great: (json['great'] as num?)?.toInt() ?? 0,
      good: (json['good'] as num?)?.toInt() ?? 0,
      miss: (json['miss'] as num?)?.toInt() ?? 0,
      early: (json['early'] as num?)?.toInt() ?? 0,
      late: (json['late'] as num?)?.toInt() ?? 0,
      dxScore: (json['dxScore'] as num?)?.toInt() ?? 0,
      comboBadge: json['comboBadge'] as String? ?? '',
    );
  }
}

class DuelState {
  const DuelState({
    this.phase = 'GAMEPLAY',
    this.song,
    this.livePlayers = const {},
    this.results = const {},
    this.resultsUntilMs = 0,
    this.syncEnabled = true,
    this.streamDelaysMs = const {},
    this.audioFocusId = '',
    this.audioMode = 'SINGLE_FOCUS',
    this.hostRendererOn = false,
    this.hostRendererPeerId = '',
    this.roundNumber = 1,
  });

  final String phase; // GAMEPLAY | RESULTS
  final DuelSongInfo? song;
  final Map<String, DuelPlayerLive> livePlayers;
  final Map<String, DuelPlayerResult> results;
  final int resultsUntilMs;
  final bool syncEnabled;
  final Map<String, int> streamDelaysMs;
  final String audioFocusId;
  final String audioMode;
  final bool hostRendererOn;
  final String hostRendererPeerId;
  final int roundNumber;

  factory DuelState.fromJson(Map<String, dynamic> json) {
    final rawLive = json['livePlayers'] as Map? ?? const {};
    final liveMap = <String, DuelPlayerLive>{};
    rawLive.forEach((k, v) {
      if (v is Map<String, dynamic>) {
        liveMap[k.toString()] = DuelPlayerLive.fromJson(v);
      }
    });
    final rawRes = json['results'] as Map? ?? const {};
    final resMap = <String, DuelPlayerResult>{};
    rawRes.forEach((k, v) {
      if (v is Map<String, dynamic>) {
        resMap[k.toString()] = DuelPlayerResult.fromJson(v);
      }
    });
    final rawDelays = json['streamDelaysMs'] as Map? ?? const {};
    final delayMap = <String, int>{};
    rawDelays.forEach((k, v) {
      if (v is num) delayMap[k.toString()] = v.toInt();
    });
    final rawSong = json['song'];
    return DuelState(
      phase: (json['phase'] as String? ?? 'GAMEPLAY').toUpperCase(),
      song: rawSong is Map<String, dynamic> ? DuelSongInfo.fromJson(rawSong) : null,
      livePlayers: liveMap,
      results: resMap,
      resultsUntilMs: (json['resultsUntilMs'] as num?)?.toInt() ?? 0,
      syncEnabled: json['syncEnabled'] as bool? ?? true,
      streamDelaysMs: delayMap,
      audioFocusId: json['audioFocusId'] as String? ?? '',
      audioMode: json['audioMode'] as String? ?? 'SINGLE_FOCUS',
      hostRendererOn: json['hostRendererOn'] as bool? ?? false,
      hostRendererPeerId: json['hostRendererPeerId'] as String? ?? '',
      roundNumber: (json['roundNumber'] as num?)?.toInt() ?? 1,
    );
  }
}

class RoomChatMessage {
  const RoomChatMessage({
    required this.id,
    required this.roomCode,
    required this.senderPeerId,
    required this.senderName,
    required this.senderPlatform,
    required this.isSystem,
    required this.side,
    required this.text,
    required this.timestampMs,
  });

  final String id;
  final String roomCode;
  final String senderPeerId;
  final String senderName;
  final String senderPlatform;
  final bool isSystem;
  final String side; // RED | BLUE | SYSTEM | ''
  final String text;
  final int timestampMs;

  factory RoomChatMessage.fromJson(Map<String, dynamic> json) {
    return RoomChatMessage(
      id: json['id'] as String? ?? '',
      roomCode: json['roomCode'] as String? ?? '',
      senderPeerId: json['senderPeerId'] as String? ?? '',
      senderName: json['senderName'] as String? ?? '星航员',
      senderPlatform: json['senderPlatform'] as String? ?? 'web',
      isSystem: json['isSystem'] as bool? ?? false,
      side: json['side'] as String? ?? '',
      text: json['text'] as String? ?? '',
      timestampMs: (json['timestampMs'] as num?)?.toInt() ?? 0,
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
    this.astrodxDuel = false,
    required this.members,
    required this.streams,
    this.chatHistory = const [],
    this.duelState,
  });

  final String roomId;
  final String roomCode;
  final String roomName;
  final String hostPeerId;
  final bool hasPassword;
  final bool astrodxDuel;
  final List<MemberInfo> members;
  final List<StreamInfo> streams;
  final List<RoomChatMessage> chatHistory;
  final DuelState? duelState;

  factory RoomSnapshot.fromJson(Map<String, dynamic> json) {
    final rawMembers = json['members'] as List? ?? const [];
    final rawStreams = json['streams'] as List? ?? const [];
    final rawChat = json['chatHistory'] as List? ?? const [];
    final rawDuel = json['duelState'];
    return RoomSnapshot(
      roomId: json['roomId'] as String? ?? '',
      roomCode: json['roomCode'] as String? ?? '',
      roomName: json['roomName'] as String? ?? '星穹观测站',
      hostPeerId: json['hostPeerId'] as String? ?? '',
      hasPassword: json['hasPassword'] as bool? ?? false,
      astrodxDuel: json['astrodxDuel'] as bool? ?? false,
      members: rawMembers
          .whereType<Map<String, dynamic>>()
          .map(MemberInfo.fromJson)
          .toList(),
      streams: rawStreams
          .whereType<Map<String, dynamic>>()
          .map(StreamInfo.fromJson)
          .toList(),
      chatHistory: rawChat
          .whereType<Map<String, dynamic>>()
          .map(RoomChatMessage.fromJson)
          .toList(),
      duelState: rawDuel is Map<String, dynamic> ? DuelState.fromJson(rawDuel) : null,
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
    this.astrodxDuel = false,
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
  final bool astrodxDuel;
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
      astrodxDuel: json['astrodxDuel'] as bool? ?? false,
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
