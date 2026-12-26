import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../discovery/lan_radar.dart';
import '../host/edge_push_bridge.dart';
import '../host/embedded_host_manager.dart';
import '../models/astra_models.dart';
import '../native_bridge/ios_broadcast_config_server.dart';
import '../native_bridge/mobile_capture_channel.dart';
import '../native_bridge/win_capture_ffi.dart';
import '../protocol/signaling_client.dart';
import 'sdp_optimizer.dart';

enum AstraConnectionState {
  disconnected,
  connecting,
  inRoom,
}

class DuelSpectatorSlot {
  DuelSpectatorSlot({
    required this.streamId,
    required this.renderer,
  });

  final String streamId;
  final RTCVideoRenderer renderer;
  RTCPeerConnection? pc;
  MediaStream? fallbackStream;
  MediaStreamTrack? audioTrack;
  final List<RTCIceCandidate> pendingIce = [];
  bool remoteDescSet = false;
  bool connected = false;
  Timer? keyframeSafetyTimer;
}

class AstraCastController extends ChangeNotifier {
  AstraCastController({
    this.enableLanRadar = true,
  });

  final bool enableLanRadar;
  final SignalingClient _signaling = SignalingClient();
  final LanRadarService _lanRadar = LanRadarService();
  final EmbeddedHostManager _hostManager = EmbeddedHostManager();
  final EdgePushBridge _edgeBridge = EdgePushBridge();
  final WindowsNativeCaptureBridge _winCapture = WindowsNativeCaptureBridge();
  final IosBroadcastConfigServer _iosConfigServer = IosBroadcastConfigServer();

  final RTCVideoRenderer remoteRenderer = RTCVideoRenderer();
  final RTCVideoRenderer localPreviewRenderer = RTCVideoRenderer();

  StreamSubscription<SignalingMessage>? _sigSub;
  StreamSubscription<bool>? _connSub;
  StreamSubscription<List<DiscoveryBeacon>>? _radarSub;
  Timer? _statsTimer;

  // User preferences
  String displayName = _defaultDisplayName();
  QualityPreset selectedPreset = QualityPreset.ultra;
  String savedRelayAddress = '';
  bool ecoShaderMode = true;
  bool preferNativeWinCapture = true;
  bool captureAudio = true;

  // Session state
  AstraConnectionState connectionState = AstraConnectionState.disconnected;
  String? peerId;
  String serverMode = 'host';
  String connectedServerAddress = '';
  List<String> hostLocalIps = const [];
  int hostPort = 7788;
  List<IceServerEntry> _iceServers = const [];
  RoomSnapshot? currentRoom;
  List<RoomChatMessage> chatMessages = const [];
  int unreadChatCount = 0;
  bool isChatVisible = false;
  List<DiscoveryBeacon> discoveredRooms = const [];
  String? statusNotice;
  String? lastError;

  // Publishing state
  bool isPublishing = false;
  bool isNativeHardwarePublishing = false;
  bool isIosExtensionPublishing = false;
  String? activePublishStreamId;
  RTCPeerConnection? _pubPC;
  MediaStream? _localMediaStream;
  StreamTelemetry publishTelemetry = const StreamTelemetry();
  List<CaptureSourceInfo> winSources = const [];
  List<DesktopCapturerSource> webRtcDesktopSources = const [];
  int _prevPubBytes = 0;
  int _prevPubStatsTs = 0;

  // Viewing state
  StreamInfo? watchingStream;
  RTCPeerConnection? _subPC;
  MediaStreamTrack? _viewerAudioTrack;
  bool viewerAudioEnabled = true;
  bool isViewerConnected = false;
  StreamTelemetry viewerTelemetry = const StreamTelemetry();
  int _prevSubBytes = 0;
  int _prevSubStatsTs = 0;

  // AstroDX Duel Multi-Stream Spectator State
  bool isDuelSpectating = false;
  bool duelSpectatorMuted = false;
  bool isAndroidNativePublishing = false;
  String notificationPermissionStatus = 'unknown'; // unknown | not_determined | granted | channel_muted | denied
  bool windowsNotifConsentGranted = false;
  DuelState duelState = const DuelState();
  DuelStageNotice? latestDuelNotice;
  Timer? _duelNoticeTimer;
  final Map<String, DuelSpectatorSlot> duelSpectators = {};
  final Set<String> _duelSubscribingIds = {};
  Process? _headlessDuelProc;
  String _activeRoomPassword = '';

  bool get watchingStreamHasAudio =>
      _viewerAudioTrack != null || (watchingStream?.hasAudio ?? false);

  bool _initialized = false;
  bool _renderersReady = false;
  bool _disposed = false;

  bool get isEmbeddedHostRunning => _hostManager.isRunning;
  bool get isWindowsNativeAvailable => _winCapture.isAvailable;
  bool get canUseWindowsNativeAnywhere =>
      Platform.isWindows &&
      _winCapture.isAvailable &&
      (isConnectedToLocalHost || _hostManager.resolveCoreBinaryPath() != null);
  bool get shouldPauseShader =>
      ecoShaderMode && (watchingStream != null || isPublishing || isDuelSpectating);
  int get signalingRttMs => _signaling.rttMs;
  bool get isAstroDxDuelRoom => currentRoom?.astrodxDuel ?? false;

  /// Base HTTP origin of the active AstraCast server (local host or cloud relay).
  String get serverHttpBase {
    final host = isConnectedToLocalHost ? '127.0.0.1:$hostPort' : connectedServerAddress;
    final clean = host.trim();
    if (clean.isEmpty) return '';
    if (clean.startsWith('http://') || clean.startsWith('https://')) {
      return clean.endsWith('/') ? clean.substring(0, clean.length - 1) : clean;
    }
    return 'http://$clean';
  }

  /// Resolves relative `/api/duel/cover/...` paths from the server into loadable HTTP URLs.
  String resolveDuelCoverUrl(String rawUrl) {
    final u = rawUrl.trim();
    if (u.isEmpty) return '';
    if (u.startsWith('http://') || u.startsWith('https://') || u.startsWith('data:')) {
      return u;
    }
    final base = serverHttpBase;
    if (base.isEmpty) return u;
    return u.startsWith('/') ? '$base$u' : '$base/$u';
  }

  /// Builds the host/server-rendered 1080p60 AstroDX Duel stage URL (for AI recognition, OBS stage, or standalone OBS audio source).
  String duelWebStageUrl({
    bool obs = false,
    bool audioOnly = false,
    bool muteStage = false,
    bool useShareableHost = false,
  }) {
    final code = currentRoom?.roomCode ?? '';
    if (code.isEmpty) return '';
    final rawHost = useShareableHost
        ? shareableServerHost
        : (isConnectedToLocalHost ? '127.0.0.1:$hostPort' : connectedServerAddress);
    if (rawHost.isEmpty) return '';
    final base = (rawHost.startsWith('http://') || rawHost.startsWith('https://'))
        ? rawHost
        : 'http://$rawHost';
    final params = <String, String>{
      'room': code,
      'mode': audioOnly ? 'audio' : (obs ? 'obs' : 'director'),
      'role': audioOnly ? 'viewer' : (obs ? 'auto' : 'host'),
    };
    if (muteStage && !audioOnly) {
      params['mute'] = '1';
    }
    if (_activeRoomPassword.isNotEmpty) {
      params['pass'] = _activeRoomPassword;
    }
    final q = Uri(queryParameters: params).query;
    return '$base/duel?$q';
  }

  bool get isConnectedToLocalHost {
    if (_hostManager.isRunning) return true;
    final lower = connectedServerAddress.toLowerCase();
    return lower.startsWith('127.0.0.1') || lower.startsWith('localhost');
  }

  String get currentPlatformTag {
    if (Platform.isWindows) return 'windows';
    if (Platform.isIOS) return 'ios';
    if (Platform.isAndroid) return 'android';
    return 'windows';
  }

  /// Shareable LAN/Relay address for inviting friends into the current room.
  String get shareableServerHost {
    if (isConnectedToLocalHost && hostLocalIps.isNotEmpty) {
      return '${hostLocalIps.first}:$hostPort';
    }
    return connectedServerAddress;
  }

  String get shareableInviteUri {
    final code = currentRoom?.roomCode ?? '';
    if (code.isEmpty || shareableServerHost.isEmpty) return '';
    return 'astra://$shareableServerHost/$code';
  }

  static String _defaultDisplayName() {
    try {
      if (Platform.isWindows) {
        final h = Platform.localHostname.trim();
        if (h.isNotEmpty) return h;
      }
    } catch (_) {}
    if (Platform.isIOS) return 'iPhone 星航员';
    if (Platform.isAndroid) return 'Android 星航员';
    return '星穹舰长';
  }

  Future<void> initialize({bool initRenderers = true}) async {
    if (_initialized) return;
    _initialized = true;

    await _loadPrefs();

    if (initRenderers) {
      try {
        await remoteRenderer.initialize();
        await localPreviewRenderer.initialize();
        _renderersReady = true;
      } catch (_) {
        _renderersReady = false;
      }
    }

    if (Platform.isWindows) {
      _winCapture.tryLoad();
      refreshWindowsSources();
    }
    if (Platform.isAndroid) {
      MobileCaptureChannel.setNativeBroadcastStoppedHandler((_) {
        if (isAndroidNativePublishing) {
          isAndroidNativePublishing = false;
          isPublishing = false;
          final sid = activePublishStreamId;
          activePublishStreamId = null;
          publishTelemetry = const StreamTelemetry();
          if (sid != null && _signaling.isConnected) {
            _signaling.send('stream.publish.stop', {'streamId': sid});
          }
          notifyListeners();
        }
      });
    }
    unawaited(refreshNotificationPermission());

    _sigSub = _signaling.messages.listen(_onSignalingMessage);
    _connSub = _signaling.connectionChanges.listen((connected) {
      if (!connected && connectionState != AstraConnectionState.disconnected) {
        _handleUnexpectedDisconnect();
      }
    });

    if (enableLanRadar) {
      _radarSub = _lanRadar.roomsStream.listen((rooms) {
        discoveredRooms = rooms;
        notifyListeners();
      });
      await _lanRadar.start();
    }

    _statsTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      _pollTelemetry();
    });
    notifyListeners();
  }

  Future<void> _loadPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      displayName = prefs.getString('astra_display_name') ?? displayName;
      selectedPreset = QualityPreset.fromId(prefs.getString('astra_quality_preset'));
      savedRelayAddress = prefs.getString('astra_relay_addr') ?? '';
      ecoShaderMode = prefs.getBool('astra_eco_shader') ?? true;
      preferNativeWinCapture = prefs.getBool('astra_prefer_native_win') ?? true;
      captureAudio = prefs.getBool('astra_capture_audio') ?? true;
      viewerAudioEnabled = prefs.getBool('astra_viewer_audio') ?? true;
      windowsNotifConsentGranted = prefs.getBool('astra_win_notif_consent') ?? false;
    } catch (_) {}
  }

  Future<void> updatePreferences({
    String? newDisplayName,
    QualityPreset? newPreset,
    String? newRelayAddress,
    bool? newEcoShaderMode,
    bool? newPreferNativeWin,
    bool? newCaptureAudio,
  }) async {
    if (newDisplayName != null && newDisplayName.trim().isNotEmpty) {
      displayName = newDisplayName.trim();
    }
    if (newPreset != null) {
      selectedPreset = newPreset;
      // Dynamically adjust bitrate if native Windows encoder is currently running!
      if (isPublishing && isNativeHardwarePublishing) {
        _winCapture.setBitrateKbps(newPreset.bitrateKbps);
      }
    }
    if (newRelayAddress != null) {
      savedRelayAddress = newRelayAddress.trim();
    }
    if (newEcoShaderMode != null) {
      ecoShaderMode = newEcoShaderMode;
    }
    if (newPreferNativeWin != null) {
      preferNativeWinCapture = newPreferNativeWin;
    }
    if (newCaptureAudio != null) {
      captureAudio = newCaptureAudio;
    }
    notifyListeners();

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('astra_display_name', displayName);
      await prefs.setString('astra_quality_preset', selectedPreset.id);
      await prefs.setString('astra_relay_addr', savedRelayAddress);
      await prefs.setBool('astra_eco_shader', ecoShaderMode);
      await prefs.setBool('astra_prefer_native_win', preferNativeWinCapture);
      await prefs.setBool('astra_capture_audio', captureAudio);
    } catch (_) {}
  }

  Future<void> refreshNotificationPermission() async {
    if (Platform.isWindows) {
      notificationPermissionStatus = windowsNotifConsentGranted ? 'granted' : 'not_determined';
      notifyListeners();
      return;
    }
    notificationPermissionStatus = await MobileCaptureChannel.checkNotificationPermission();
    notifyListeners();
  }

  Future<bool> requestSystemNotificationPermission() async {
    if (Platform.isWindows) {
      await MobileCaptureChannel.requestNotificationPermission();
      windowsNotifConsentGranted = true;
      notificationPermissionStatus = 'granted';
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('astra_win_notif_consent', true);
      } catch (_) {}
      notifyListeners();
      return true;
    }
    final ok = await MobileCaptureChannel.requestNotificationPermission();
    notificationPermissionStatus = await MobileCaptureChannel.checkNotificationPermission();
    notifyListeners();
    return ok || notificationPermissionStatus == 'granted';
  }

  Future<void> openSystemNotificationSettings() async {
    await MobileCaptureChannel.openNotificationSettings();
  }

  void toggleViewerAudio() {
    viewerAudioEnabled = !viewerAudioEnabled;
    _applyViewerAudioState();
    SharedPreferences.getInstance()
        .then((p) => p.setBool('astra_viewer_audio', viewerAudioEnabled))
        .catchError((_) => false);
    notifyListeners();
  }

  void _applyViewerAudioState() {
    final track = _viewerAudioTrack;
    if (track == null) return;
    try {
      track.enabled = viewerAudioEnabled;
      unawaited(Helper.setVolume(viewerAudioEnabled ? 1.0 : 0.0, track));
    } catch (_) {}
  }

  void toggleDuelSpectatorMute() {
    duelSpectatorMuted = !duelSpectatorMuted;
    _applyDuelSpectatorAudioRouting();
    notifyListeners();
  }

  String? activeDuelAudioFocusId() {
    final preferred = duelState.audioFocusId;
    if (preferred.isNotEmpty && duelSpectators[preferred]?.audioTrack != null) {
      return preferred;
    }
    for (final entry in duelSpectators.entries) {
      if (entry.value.audioTrack != null) {
        return entry.key;
      }
    }
    return null;
  }

  void _applyDuelSpectatorAudioRouting() {
    final focusId = activeDuelAudioFocusId();
    for (final entry in duelSpectators.entries) {
      final track = entry.value.audioTrack;
      if (track == null) continue;
      final audible = !duelSpectatorMuted && entry.key == focusId;
      try {
        track.enabled = audible;
        unawaited(Helper.setVolume(audible ? 1.0 : 0.0, track));
      } catch (_) {}
    }
  }

  void refreshWindowsSources() {
    if (!Platform.isWindows) return;
    winSources = _winCapture.listSources();
    notifyListeners();
  }

  Future<List<DesktopCapturerSource>> refreshWebRtcDesktopSources() async {
    if (!Platform.isWindows) return const [];
    try {
      final list = await desktopCapturer.getSources(
        types: [SourceType.Screen, SourceType.Window],
      );
      webRtcDesktopSources = list;
      notifyListeners();
      return list;
    } catch (_) {
      return webRtcDesktopSources;
    }
  }

  void clearError() {
    lastError = null;
    notifyListeners();
  }

  void clearDuelNotice() {
    _duelNoticeTimer?.cancel();
    _duelNoticeTimer = null;
    if (latestDuelNotice != null) {
      latestDuelNotice = null;
      notifyListeners();
    }
  }

  void setChatVisibility(bool visible) {
    isChatVisible = visible;
    if (visible && unreadChatCount > 0) {
      unreadChatCount = 0;
      notifyListeners();
    }
  }

  void sendChatMessage(String rawText) {
    final text = rawText.trim();
    if (text.isEmpty || currentRoom == null || !_signaling.isConnected) return;
    _signaling.send('chat.send', {'text': text});
  }

  /// Windows Host Mode: spawns local embedded `astracast-core.exe` SFU and creates a room.
  Future<void> createLocalHostRoom({
    required String roomName,
    String password = '',
    bool astrodxDuel = false,
  }) async {
    lastError = null;
    statusNotice = '正在点燃本地星域主机引擎...';
    connectionState = AstraConnectionState.connecting;
    notifyListeners();

    try {
      final boundPort = await _hostManager.startHost(preferredPort: 7788);
      await _connectAndCreateRoom(
        serverAddress: '127.0.0.1:$boundPort',
        roomName: roomName,
        password: password,
        astrodxDuel: astrodxDuel,
      );
    } catch (e) {
      await _hostManager.stopHost();
      connectionState = AstraConnectionState.disconnected;
      lastError = e.toString().replaceFirst('Exception: ', '');
      statusNotice = null;
      notifyListeners();
    }
  }

  /// Relay Mode: creates a room on an external `astracast-core` server (works on Win/Android/iOS).
  Future<void> createRelayRoom({
    required String serverAddress,
    required String roomName,
    String password = '',
    bool astrodxDuel = false,
  }) async {
    lastError = null;
    statusNotice = '正在连接星域中继服务器...';
    connectionState = AstraConnectionState.connecting;
    notifyListeners();

    try {
      await updatePreferences(newRelayAddress: serverAddress);
      await _connectAndCreateRoom(
        serverAddress: serverAddress,
        roomName: roomName,
        password: password,
        astrodxDuel: astrodxDuel,
      );
    } catch (e) {
      connectionState = AstraConnectionState.disconnected;
      lastError = e.toString().replaceFirst('Exception: ', '');
      statusNotice = null;
      notifyListeners();
    }
  }

  Future<void> _connectAndCreateRoom({
    required String serverAddress,
    required String roomName,
    required String password,
    bool astrodxDuel = false,
  }) async {
    final welcome = await _signaling.connect(serverAddress);
    _applyWelcome(serverAddress, welcome.payload);

    final resp = await _signaling.request('room.create', {
      'roomName': roomName.trim().isEmpty ? '$displayName 的星域' : roomName.trim(),
      'displayName': displayName,
      'platform': currentPlatformTag,
      'password': password,
      'astrodxDuel': astrodxDuel,
    });

    _activeRoomPassword = password;
    if (resp.payload is Map<String, dynamic>) {
      currentRoom = RoomSnapshot.fromJson(resp.payload as Map<String, dynamic>);
      duelState = currentRoom!.duelState ?? const DuelState();
    }
    if (currentRoom?.astrodxDuel == true) {
      unawaited(refreshNotificationPermission());
    }
    connectionState = AstraConnectionState.inRoom;
    statusNotice = null;
    notifyListeners();
  }

  /// Joins any Host or Relay room by server address + 6-character Star Code.
  Future<void> joinRoom({
    required String serverAddress,
    required String roomCode,
    String password = '',
  }) async {
    lastError = null;
    statusNotice = '正在跃迁至目标星域...';
    connectionState = AstraConnectionState.connecting;
    notifyListeners();

    try {
      final welcome = await _signaling.connect(serverAddress);
      _applyWelcome(serverAddress, welcome.payload);

      final resp = await _signaling.request('room.join', {
        'roomCode': roomCode.trim().toUpperCase(),
        'displayName': displayName,
        'platform': currentPlatformTag,
        'password': password,
      });

      _activeRoomPassword = password;
      if (resp.payload is Map<String, dynamic>) {
        currentRoom = RoomSnapshot.fromJson(resp.payload as Map<String, dynamic>);
        duelState = currentRoom!.duelState ?? const DuelState();
        chatMessages = List<RoomChatMessage>.from(currentRoom!.chatHistory);
        unreadChatCount = 0;
      }
      if (currentRoom?.astrodxDuel == true) {
        unawaited(refreshNotificationPermission());
      }
      connectionState = AstraConnectionState.inRoom;
      statusNotice = null;
      notifyListeners();
    } catch (e) {
      await _signaling.disconnect();
      connectionState = AstraConnectionState.disconnected;
      lastError = e.toString().replaceFirst('Exception: ', '');
      statusNotice = null;
      notifyListeners();
    }
  }

  void _applyWelcome(String serverAddress, dynamic payload) {
    connectedServerAddress = serverAddress;
    if (payload is Map<String, dynamic>) {
      peerId = payload['peerId'] as String?;
      serverMode = payload['serverMode'] as String? ?? 'host';
      hostPort = (payload['port'] as num?)?.toInt() ?? 7788;
      final rawIps = payload['localIps'] as List? ?? const [];
      hostLocalIps = rawIps.map((e) => e.toString()).toList();
      final rawIce = payload['iceServers'] as List? ?? const [];
      _iceServers = rawIce
          .whereType<Map<String, dynamic>>()
          .map(IceServerEntry.fromJson)
          .toList();
    }
  }

  Future<void> leaveRoom() async {
    await stopScreenShare();
    await stopWatching();
    await exitDuelSpectatorMode();
    _stopHeadlessDuelRenderer();
    if (_signaling.isConnected) {
      _signaling.send('room.leave');
    }
    await _signaling.disconnect();
    if (_hostManager.isRunning) {
      await _hostManager.stopHost();
    }
    currentRoom = null;
    duelState = const DuelState();
    clearDuelNotice();
    _activeRoomPassword = '';
    chatMessages = const [];
    unreadChatCount = 0;
    connectionState = AstraConnectionState.disconnected;
    statusNotice = null;
    notifyListeners();
  }

  // ===========================================================================
  // Publishing Screen Share (Windows Native DXGI+NVENC / Android / iOS / WebRTC)
  // ===========================================================================

  Future<void> startScreenShare({
    QualityPreset? preset,
    CaptureSourceInfo? windowsSource,
    DesktopCapturerSource? desktopSource,
    bool? forceUseNativeWindows,
    bool? withAudio,
  }) async {
    if (currentRoom == null) return;
    await stopScreenShare();

    final p = preset ?? selectedPreset;
    final enableAudio = withAudio ?? captureAudio;
    await updatePreferences(newPreset: p, newCaptureAudio: enableAudio);

    lastError = null;
    final useNativeWin = Platform.isWindows &&
        (forceUseNativeWindows ?? preferNativeWinCapture) &&
        canUseWindowsNativeAnywhere;

    if (useNativeWin) {
      if (isConnectedToLocalHost) {
        await _startWindowsNativeHardwareShare(p, windowsSource, enableAudio);
      } else {
        await _startWindowsRemoteHardwareShare(p, windowsSource, enableAudio);
      }
    } else if (Platform.isIOS && await MobileCaptureChannel.isIosBroadcastExtensionReady()) {
      await _startIosSystemBroadcastShare(p, enableAudio);
    } else if (Platform.isAndroid) {
      final startedNative = await _startAndroidNativeBroadcastShare(p, enableAudio);
      if (!startedNative) {
        await _startWebRtcScreenShare(p, desktopSource, enableAudio);
      }
    } else {
      await _startWebRtcScreenShare(p, desktopSource, enableAudio);
    }
  }

  /// Android API 29+ single-token native MediaProjection + H.264 + AudioPlaybackCapture Opus direct ingest.
  /// Returns true when launched or cancelled cleanly by user; returns false to trigger WebRTC fallback cleanly.
  Future<bool> _startAndroidNativeBroadcastShare(QualityPreset preset, bool enableAudio) async {
    String? armedStreamId;
    try {
      bool audioGranted = false;
      if (enableAudio) {
        audioGranted = await MobileCaptureChannel.requestAudioCapturePermission();
      }
      final wantAudio = enableAudio && audioGranted;

      statusNotice = '正在准备 Android 硬件音画直推管道...';
      notifyListeners();

      final resp = await _signaling.request('stream.publish.start', {
        'title': '$displayName 的 Android 屏幕',
        'sourceType': 'screen',
        'width': preset.width,
        'height': preset.height,
        'fps': preset.fps,
        'maxBitrateKbps': preset.bitrateKbps,
        'codec': 'H264',
        'encoderName': wantAudio
            ? 'Android MediaCodec H.264 + AudioPlaybackCapture Opus'
            : 'Android MediaCodec H.264',
        'mode': 'native_ingest',
        'hasAudio': wantAudio,
        'audioCodec': wantAudio ? 'audio/opus' : '',
        'waitForIngest': true,
        'detachOnDisconnect': true,
      });

      final payload = resp.payload as Map<String, dynamic>;
      final streamMap = payload['stream'] as Map<String, dynamic>;
      final streamId = streamMap['streamId'] as String;
      armedStreamId = streamId;
      final ingestPort = (payload['ingestPort'] as num?)?.toInt() ?? 0;
      final ingestToken = payload['ingestToken'] as String? ?? '';

      if (ingestPort <= 0 || ingestToken.isEmpty) {
        _signaling.send('stream.publish.stop', {'streamId': streamId});
        return false;
      }

      String serverHost = _extractServerHost(connectedServerAddress);
      if ((serverHost.isEmpty || serverHost == '127.0.0.1' || serverHost == 'localhost') &&
          hostLocalIps.isNotEmpty) {
        serverHost = hostLocalIps.first;
      }
      if (serverHost.isEmpty) {
        _signaling.send('stream.publish.stop', {'streamId': streamId});
        return false;
      }

      final res = await MobileCaptureChannel.startNativeAndroidBroadcast(
        host: serverHost,
        port: ingestPort,
        token: ingestToken,
        width: preset.width,
        height: preset.height,
        fps: preset.fps,
        bitrateKbps: preset.bitrateKbps,
        captureAudio: wantAudio,
        title: 'AstraCast 星穹映界正在共享屏幕',
        description: wantAudio
            ? '${preset.title} · 同步游戏音频'
            : '${preset.title} · 仅画面',
      );

      final ok = res['ok'] == true;
      final reason = res['reason']?.toString() ?? '';
      if (!ok) {
        _signaling.send('stream.publish.stop', {'streamId': streamId});
        if (reason == 'cancelled') {
          statusNotice = null;
          lastError = '已取消屏幕共享授权';
          notifyListeners();
          return true; // Do not re-prompt WebRTC fallback when user tapped Cancel
        }
        return false;
      }

      activePublishStreamId = streamId;
      isPublishing = true;
      isAndroidNativePublishing = true;
      statusNotice = null;
      publishTelemetry = StreamTelemetry(
        width: preset.width,
        height: preset.height,
        fps: preset.fps.toDouble(),
        bitrateKbps: preset.bitrateKbps.toDouble(),
        rttMs: _signaling.rttMs,
        codec: 'H264',
        encoderName: (res['hasAudio'] == true) ? 'MediaCodec + 游戏音频' : 'MediaCodec H.264',
        isHardware: true,
      );
      notifyListeners();
      return true;
    } catch (_) {
      if (armedStreamId != null && _signaling.isConnected) {
        _signaling.send('stream.publish.stop', {'streamId': armedStreamId});
      }
      return false;
    }
  }

  String _extractServerHost(String rawAddress) {
    final trimmed = rawAddress.trim();
    if (trimmed.isEmpty) return '';
    final normalized = trimmed.contains('://') ? trimmed : 'http://$trimmed';
    final uri = Uri.tryParse(normalized);
    if (uri != null && uri.host.isNotEmpty) {
      return uri.host;
    }
    return trimmed.split(':').first;
  }

  /// Zero-App-Group iOS full-system screen sharing via embedded `AstraBroadcastExtension.appex`:
  /// 1. Arms an authenticated `native_ingest` slot on `astracast-core` (ZeroTier / LAN / Cloud Relay).
  /// 2. Hosts a temporary loopback config endpoint (`127.0.0.1:47891/config`) while AstraCast is in foreground.
  /// 3. Triggers Apple's `RPSystemBroadcastPickerView` so the extension fetches config in 1ms and streams
  ///    VideoToolbox hardware H.264 directly to the host even after switching to other apps or 3D games!
  Future<void> _startIosSystemBroadcastShare(QualityPreset preset, bool enableAudio) async {
    statusNotice = '正在准备 iOS 全系统 VideoToolbox 硬件推流管道...';
    notifyListeners();

    try {
      await MobileCaptureChannel.prepareMobileScreenCapture(
        title: 'AstraCast 星穹映界正在共享屏幕',
        description: '${preset.title} (${preset.width}x${preset.height} @ ${preset.fps}fps)',
      );

      final resp = await _signaling.request('stream.publish.start', {
        'title': '$displayName 的 iPhone 屏幕',
        'sourceType': 'screen',
        'width': preset.width,
        'height': preset.height,
        'fps': preset.fps,
        'maxBitrateKbps': preset.bitrateKbps,
        'codec': 'H264',
        'encoderName': enableAudio
            ? 'iOS ReplayKit + VideoToolbox + AudioToolbox Opus'
            : 'iOS ReplayKit + VideoToolbox H.264',
        'mode': 'native_ingest',
        'hasAudio': enableAudio,
        'audioCodec': enableAudio ? 'audio/opus' : '',
        'waitForIngest': true,
        'detachOnDisconnect': true,
      });

      final payload = resp.payload as Map<String, dynamic>;
      final streamMap = payload['stream'] as Map<String, dynamic>;
      final streamId = streamMap['streamId'] as String;
      final ingestPort = (payload['ingestPort'] as num?)?.toInt() ?? 0;
      final ingestToken = payload['ingestToken'] as String? ?? '';

      if (ingestPort <= 0 || ingestToken.isEmpty) {
        _signaling.send('stream.publish.stop', {'streamId': streamId});
        throw Exception('当前主机/中继服务器版本较旧，请将电脑端或云端更新至最新版以开启 iOS 全系统硬件推流');
      }

      String serverHost = _extractServerHost(connectedServerAddress);
      if ((serverHost.isEmpty || serverHost == '127.0.0.1' || serverHost == 'localhost') &&
          hostLocalIps.isNotEmpty) {
        serverHost = hostLocalIps.first;
      }
      if (serverHost.isEmpty) {
        _signaling.send('stream.publish.stop', {'streamId': streamId});
        throw Exception('未能解析主机 IP 地址，请重新进入星域房间后重试');
      }

      await _iosConfigServer.start(
        host: serverHost,
        port: ingestPort,
        token: ingestToken,
        width: preset.width,
        height: preset.height,
        fps: preset.fps,
        bitrateKbps: preset.bitrateKbps,
        captureAudio: enableAudio,
        onFetched: () {
          if (isIosExtensionPublishing && !isPublishing) {
            statusNotice = '录屏扩展已就绪，正在连接主机 ($serverHost:$ingestPort)...';
            notifyListeners();
          }
        },
      );

      activePublishStreamId = streamId;
      isIosExtensionPublishing = true;
      publishTelemetry = StreamTelemetry(
        width: preset.width,
        height: preset.height,
        fps: preset.fps.toDouble(),
        bitrateKbps: preset.bitrateKbps.toDouble(),
        rttMs: _signaling.rttMs,
        codec: 'H264',
        encoderName: 'ReplayKit VideoToolbox',
        isHardware: true,
      );

      final popped = await MobileCaptureChannel.showIosBroadcastPicker();
      statusNotice = popped
          ? '请在弹出的系统面板中点击「开始直播」，开启后可自由切换到其他 App 或游戏'
          : '未能自动弹出系统面板，请下拉 iOS 控制中心长按「屏幕录制」选择 AstraCast 屏幕投映';
      notifyListeners();
    } catch (e) {
      await stopScreenShare();
      lastError = e.toString().replaceFirst('Exception: ', '');
      statusNotice = null;
      notifyListeners();
    }
  }

  /// Streams Windows C++20 DXGI+NVENC (+ optional WASAPI Loopback audio) directly to ANY remote cloud relay SFU via `edge-push`.
  Future<void> _startWindowsRemoteHardwareShare(
    QualityPreset preset,
    CaptureSourceInfo? chosenSource,
    bool enableAudio,
  ) async {
    refreshWindowsSources();
    final source = chosenSource ??
        (winSources.isNotEmpty
            ? winSources.firstWhere((s) => !s.isWindow && s.isPrimary, orElse: () => winSources.first)
            : const CaptureSourceInfo(
                isWindow: false,
                adapterIndex: 0,
                outputIndex: 0,
                hwnd: 0,
                width: 1920,
                height: 1080,
                isPrimary: true,
                name: '主显示器',
              ));

    final coreBin = _hostManager.resolveCoreBinaryPath();
    if (coreBin == null) {
      lastError = '未找到 astracast-core.exe，无法启用云端硬件直推桥接';
      notifyListeners();
      return;
    }

    statusNotice = '正在启动 RTX/DXGI 硬件编码并连接云端 SFU...';
    notifyListeners();

    try {
      final resp = await _signaling.request('stream.publish.start', {
        'title': source.name,
        'sourceType': source.isWindow ? 'window' : 'screen',
        'width': preset.width,
        'height': preset.height,
        'fps': preset.fps,
        'maxBitrateKbps': preset.bitrateKbps,
        'codec': 'H264',
        'encoderName': 'Windows Hardware MFT (NVENC/QSV/AMF)',
        'mode': 'webrtc',
        'hasAudio': enableAudio,
        'audioCodec': enableAudio ? 'audio/opus' : '',
      });

      final payload = resp.payload as Map<String, dynamic>;
      final streamMap = payload['stream'] as Map<String, dynamic>;
      final streamId = streamMap['streamId'] as String;
      activePublishStreamId = streamId;

      _edgeBridge.onIceCandidate = (cand) {
        _signaling.send('webrtc.ice', {
          'role': 'publish',
          'streamId': streamId,
          'candidate': cand,
        });
      };
      _edgeBridge.onError = (msg) {
        lastError = '云端推流桥接错误：$msg';
        notifyListeners();
      };

      final ready = await _edgeBridge.start(
        coreBinaryPath: coreBin,
        iceServers: _iceServers,
        hasAudio: enableAudio,
      );

      final parts = ready.ingestAddr.split(':');
      if (parts.length != 2) {
        throw Exception('无效的边缘推流地址: ${ready.ingestAddr}');
      }
      final started = _winCapture.startStream(
        source: source,
        preset: preset,
        ingestHost: parts[0],
        ingestPort: int.tryParse(parts[1]) ?? 0,
        ingestToken: ready.ingestToken,
        captureAudio: enableAudio,
      );
      if (!started) {
        final st = _winCapture.getStats();
        throw Exception(st?.lastError.isNotEmpty == true ? st!.lastError : '无法启动本地硬件编码器');
      }

      _signaling.send('webrtc.offer', {
        'role': 'publish',
        'streamId': streamId,
        'type': 'offer',
        'sdp': ready.offerSdp,
      });

      isPublishing = true;
      isNativeHardwarePublishing = true;
      statusNotice = null;
      notifyListeners();
    } catch (e) {
      await stopScreenShare();
      lastError = e.toString().replaceFirst('Exception: ', '');
      statusNotice = null;
      notifyListeners();
    }
  }

  Future<void> _startWindowsNativeHardwareShare(
    QualityPreset preset,
    CaptureSourceInfo? chosenSource,
    bool enableAudio,
  ) async {
    refreshWindowsSources();
    final source = chosenSource ??
        (winSources.isNotEmpty
            ? winSources.firstWhere((s) => !s.isWindow && s.isPrimary, orElse: () => winSources.first)
            : const CaptureSourceInfo(
                isWindow: false,
                adapterIndex: 0,
                outputIndex: 0,
                hwnd: 0,
                width: 1920,
                height: 1080,
                isPrimary: true,
                name: '主显示器',
              ));

    statusNotice = '正在启动 Windows DXGI + 硬件编码管线...';
    notifyListeners();

    try {
      final resp = await _signaling.request('stream.publish.start', {
        'title': source.name,
        'sourceType': source.isWindow ? 'window' : 'screen',
        'width': preset.width,
        'height': preset.height,
        'fps': preset.fps,
        'maxBitrateKbps': preset.bitrateKbps,
        'codec': 'H264',
        'encoderName': 'Windows Hardware MFT (NVENC/QSV/AMF)',
        'mode': 'native_ingest',
        'hasAudio': enableAudio,
        'audioCodec': enableAudio ? 'audio/opus' : '',
      });

      final payload = resp.payload as Map<String, dynamic>;
      final streamMap = payload['stream'] as Map<String, dynamic>;
      final streamId = streamMap['streamId'] as String;
      final ingestAddr = payload['ingestAddr'] as String? ?? '';
      final ingestToken = payload['ingestToken'] as String? ?? '';

      final parts = ingestAddr.split(':');
      if (parts.length != 2) {
        throw Exception('无效的本地推流管道地址: $ingestAddr');
      }
      final ingestHost = parts[0];
      final ingestPort = int.tryParse(parts[1]) ?? 0;

      final started = _winCapture.startStream(
        source: source,
        preset: preset,
        ingestHost: ingestHost,
        ingestPort: ingestPort,
        ingestToken: ingestToken,
        captureAudio: enableAudio,
      );
      if (!started) {
        final st = _winCapture.getStats();
        _signaling.send('stream.publish.stop', {'streamId': streamId});
        throw Exception(st?.lastError.isNotEmpty == true ? st!.lastError : '无法启动本地硬件编码器');
      }

      activePublishStreamId = streamId;
      isPublishing = true;
      isNativeHardwarePublishing = true;
      statusNotice = null;
      notifyListeners();
    } catch (e) {
      lastError = e.toString().replaceFirst('Exception: ', '');
      statusNotice = null;
      notifyListeners();
    }
  }

  Future<void> _startWebRtcScreenShare(
    QualityPreset preset,
    DesktopCapturerSource? chosenDesktopSource,
    bool enableAudio,
  ) async {
    statusNotice = '正在请求屏幕共享权限并初始化捕获源...';
    notifyListeners();

    try {
      String streamTitle = '$displayName 的屏幕';
      String sourceType = 'screen';
      late final Map<String, dynamic> constraints;

      if (Platform.isAndroid) {
        // Android 14/15 (API 34/35) strict 3-step lifecycle:
        // 1. Show system MediaProjection consent dialog first (grants android:project_media)
        final granted = await Helper.requestCapturePermission();
        if (!granted) {
          throw Exception('已取消屏幕共享授权');
        }
        // 2. Start foreground service (mediaProjection type) and await startForeground() ready
        statusNotice = '正在启动系统录屏保活服务...';
        notifyListeners();
        final fgsReady = await MobileCaptureChannel.prepareMobileScreenCapture(
          title: 'AstraCast 星穹映界正在共享屏幕',
          description: '${preset.title} (${preset.width}x${preset.height} @ ${preset.fps}fps)',
        );
        if (!fgsReady) {
          throw Exception('系统录屏前台服务启动失败，请确认通知与录屏权限');
        }
        // 3. Call getDisplayMedia using the cached MediaProjection grant (with optional audio capture)
        constraints = <String, dynamic>{
          'audio': enableAudio,
          'video': {
            'mandatory': {
              'minWidth': preset.width,
              'minHeight': preset.height,
              'minFrameRate': preset.fps,
            },
          },
        };
      } else if (Platform.isWindows) {
        // Windows flutter_webrtc requires desktopCapturer.getSources() to populate native
        // sources_ BEFORE getDisplayMedia(), and reads FPS from video.mandatory.frameRate (double).
        final sources = await refreshWebRtcDesktopSources();
        DesktopCapturerSource? target = chosenDesktopSource;
        if (target == null && sources.isNotEmpty) {
          target = sources.firstWhere(
            (s) => s.type == SourceType.Screen,
            orElse: () => sources.first,
          );
        }
        if (target == null) {
          throw Exception('未检测到可共享的 Windows 显示器或窗口源');
        }
        streamTitle = target.name.trim().isNotEmpty ? target.name.trim() : streamTitle;
        sourceType = target.type == SourceType.Window ? 'window' : 'screen';
        constraints = <String, dynamic>{
          'audio': enableAudio,
          'video': {
            'deviceId': {'exact': target.id},
            'mandatory': {
              'frameRate': preset.fps.toDouble(),
            },
          },
        };
      } else if (Platform.isIOS) {
        await MobileCaptureChannel.prepareMobileScreenCapture(
          title: 'AstraCast 星穹映界正在共享屏幕',
          description: '${preset.title} (${preset.width}x${preset.height} @ ${preset.fps}fps)',
        );
        // Safe fallback when AstraBroadcastExtension.appex was stripped during sideloading:
        // uses built-in in-app RPScreenRecorder (never dereferences NULL App Group container).
        constraints = <String, dynamic>{
          'audio': false,
          'video': true,
        };
      } else {
        constraints = <String, dynamic>{
          'audio': false,
          'video': {
            'width': {'ideal': preset.width},
            'height': {'ideal': preset.height},
            'frameRate': {'ideal': preset.fps},
          },
        };
      }

      statusNotice = '正在建立 1080p${preset.fps} 硬件推流链路...';
      notifyListeners();

      MediaStream mediaStream;
      try {
        mediaStream = await navigator.mediaDevices.getDisplayMedia(constraints);
      } catch (_) {
        // Graceful fallback if OS refuses display audio track: retry video-only cleanly
        if (constraints['audio'] == true) {
          final fallback = Map<String, dynamic>.from(constraints)..['audio'] = false;
          mediaStream = await navigator.mediaDevices.getDisplayMedia(fallback);
        } else {
          rethrow;
        }
      }
      final videoTracks = mediaStream.getVideoTracks();
      final audioTracks = mediaStream.getAudioTracks();
      if (videoTracks.isEmpty) {
        await mediaStream.dispose();
        throw Exception('未获取到有效的视频屏幕轨道');
      }
      final videoTrack = videoTracks.first;
      final audioTrack = audioTracks.isNotEmpty ? audioTracks.first : null;

      _localMediaStream = mediaStream;
      if (_renderersReady) {
        localPreviewRenderer.srcObject = mediaStream;
      }

      videoTrack.onEnded = () {
        unawaited(stopScreenShare());
      };

      final resp = await _signaling.request('stream.publish.start', {
        'title': streamTitle,
        'sourceType': sourceType,
        'width': preset.width,
        'height': preset.height,
        'fps': preset.fps,
        'maxBitrateKbps': preset.bitrateKbps,
        'codec': 'H264',
        'encoderName': Platform.isIOS
            ? 'VideoToolbox H.264'
            : (Platform.isAndroid ? 'MediaCodec H.264' : 'WebRTC H.264'),
        'mode': 'webrtc',
        'hasAudio': audioTrack != null,
        'audioCodec': audioTrack != null ? 'audio/opus' : '',
      });

      final payload = resp.payload as Map<String, dynamic>;
      final streamMap = payload['stream'] as Map<String, dynamic>;
      final streamId = streamMap['streamId'] as String;
      activePublishStreamId = streamId;

      final pc = await createPeerConnection(_rtcConfig());
      _pubPC = pc;

      pc.onIceCandidate = (cand) {
        if (cand.candidate == null) return;
        _signaling.send('webrtc.ice', {
          'role': 'publish',
          'streamId': streamId,
          'candidate': {
            'candidate': cand.candidate,
            'sdpMid': cand.sdpMid,
            'sdpMLineIndex': cand.sdpMLineIndex,
          },
        });
      };

      final sender = await pc.addTrack(videoTrack, mediaStream);
      if (audioTrack != null) {
        try {
          await pc.addTrack(audioTrack, mediaStream);
        } catch (_) {}
      }
      try {
        final params = sender.parameters;
        params.degradationPreference = RTCDegradationPreference.MAINTAIN_FRAMERATE;
        if (params.encodings != null && params.encodings!.isNotEmpty) {
          final enc = params.encodings!.first;
          enc.maxBitrate = preset.bitrateKbps * 1000;
          enc.maxFramerate = preset.fps;
          // On Android, flutter_webrtc captures the full native 2K+/3K display panel;
          // downscaling by 1.5x–2.0x dramatically cuts encode latency & packet loss over cloud relays.
          if (Platform.isAndroid) {
            enc.scaleResolutionDownBy = preset.height <= 720 ? 2.0 : 1.5;
          }
        }
        await sender.setParameters(params);
      } catch (_) {
        // Some platforms configure bitrate primarily via SDP fmtp.
      }

      final offer = await pc.createOffer({'offerToReceiveVideo': false, 'offerToReceiveAudio': false});
      String finalOfferSdp = offer.sdp ?? '';
      try {
        final tunedSdp = SdpOptimizer.optimizeVideoSdp(
          finalOfferSdp,
          maxBitrateKbps: preset.bitrateKbps,
        );
        await pc.setLocalDescription(RTCSessionDescription(tunedSdp, offer.type));
        finalOfferSdp = tunedSdp;
      } catch (_) {
        await pc.setLocalDescription(offer);
      }

      _signaling.send('webrtc.offer', {
        'role': 'publish',
        'streamId': streamId,
        'type': 'offer',
        'sdp': finalOfferSdp,
      });

      isPublishing = true;
      isNativeHardwarePublishing = false;
      statusNotice = null;
      notifyListeners();
    } catch (e) {
      await stopScreenShare();
      lastError = e.toString().replaceFirst('Exception: ', '');
      statusNotice = null;
      notifyListeners();
    }
  }

  Future<void> stopScreenShare() async {
    final streamId = activePublishStreamId;
    activePublishStreamId = null;

    if (isNativeHardwarePublishing) {
      _winCapture.stopStream();
    }
    if (isAndroidNativePublishing) {
      await MobileCaptureChannel.stopNativeAndroidBroadcast();
    }
    await _edgeBridge.stop();
    await _iosConfigServer.stop();
    isNativeHardwarePublishing = false;
    isIosExtensionPublishing = false;
    isAndroidNativePublishing = false;

    if (_pubPC != null) {
      try {
        await _pubPC!.close();
      } catch (_) {}
      _pubPC = null;
    }

    if (_localMediaStream != null) {
      for (final t in _localMediaStream!.getTracks()) {
        await t.stop();
      }
      await _localMediaStream!.dispose();
      _localMediaStream = null;
    }
    if (_renderersReady) {
      localPreviewRenderer.srcObject = null;
    }

    await MobileCaptureChannel.stopMobileScreenCapture();

    if (streamId != null && _signaling.isConnected) {
      _signaling.send('stream.publish.stop', {'streamId': streamId});
    }

    isPublishing = false;
    publishTelemetry = const StreamTelemetry();
    _prevPubBytes = 0;
    _prevPubStatsTs = 0;
    notifyListeners();
  }

  // ===========================================================================
  // Subscribing & Viewing Streams (1080p60 Hardware Decoded Texture)
  // ===========================================================================

  Future<void> watchStream(StreamInfo stream) async {
    if (watchingStream?.streamId == stream.streamId && _subPC != null) return;
    await stopWatching();

    watchingStream = stream;
    isViewerConnected = false;
    viewerTelemetry = StreamTelemetry(
      width: stream.width,
      height: stream.height,
      codec: stream.codec,
      encoderName: stream.encoderName,
    );
    notifyListeners();

    try {
      _signaling.send('stream.subscribe', {'streamId': stream.streamId});
    } catch (e) {
      lastError = '订阅视频流失败: $e';
      notifyListeners();
    }
  }

  Future<void> stopWatching() async {
    final prev = watchingStream;
    watchingStream = null;
    isViewerConnected = false;

    if (prev != null && _signaling.isConnected) {
      _signaling.send('stream.unsubscribe', {'streamId': prev.streamId});
    }

    if (_subPC != null) {
      try {
        await _subPC!.close();
      } catch (_) {}
      _subPC = null;
    }
    _viewerAudioTrack = null;
    if (_renderersReady) {
      remoteRenderer.srcObject = null;
    }

    viewerTelemetry = const StreamTelemetry();
    _prevSubBytes = 0;
    _prevSubStatsTs = 0;
    notifyListeners();
  }

  void requestViewerKeyframe() {
    final s = watchingStream;
    if (s == null || !_signaling.isConnected) return;
    _signaling.send('stream.keyframe', {'streamId': s.streamId});
  }

  // ===========================================================================
  // AstroDX Duel Multi-Stream Synchronized Spectator Mode ([观战模式])
  // ===========================================================================

  Future<void> enterDuelSpectatorMode() async {
    if (currentRoom == null) return;
    await stopWatching();
    isDuelSpectating = true;
    notifyListeners();
    await _syncDuelSpectatorSubscriptions();
    // On Windows host/desktop, automatically spin up a silent headless Chromium AI engine
    // if no OBS source or external browser renderer is already running, so in-app Spectator Mode
    // gets 100% automatic song detection, 14Hz scoring, visual sync & 5s ranking without opening a browser!
    unawaited(_ensureHeadlessDuelRendererIfNeeded());
  }

  Future<void> exitDuelSpectatorMode() async {
    if (!isDuelSpectating && duelSpectators.isEmpty && _duelSubscribingIds.isEmpty) return;
    isDuelSpectating = false;
    _duelSubscribingIds.clear();
    final ids = duelSpectators.keys.toList();
    for (final sid in ids) {
      await _removeDuelSpectatorSlot(sid);
    }
    notifyListeners();
  }

  String? _findHeadlessBrowserBinary() {
    if (!Platform.isWindows) return null;
    const candidates = [
      r'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe',
      r'C:\Program Files\Microsoft\Edge\Application\msedge.exe',
      r'C:\Program Files\Google\Chrome\Application\chrome.exe',
      r'C:\Program Files (x86)\Google\Chrome\Application\chrome.exe',
    ];
    for (final p in candidates) {
      if (File(p).existsSync()) return p;
    }
    return null;
  }

  Future<void> _ensureHeadlessDuelRendererIfNeeded() async {
    if (!Platform.isWindows || currentRoom == null || !currentRoom!.astrodxDuel) return;
    if (duelState.hostRendererOn || _headlessDuelProc != null) return;
    // Only auto-start on the host machine (or when connected to local embedded host)
    final isHostPeer = currentRoom!.hostPeerId == peerId || isConnectedToLocalHost;
    if (!isHostPeer) return;

    final browser = _findHeadlessBrowserBinary();
    if (browser == null) return;
    final url = duelWebStageUrl(obs: true, useShareableHost: false);
    if (url.isEmpty) return;

    try {
      final profileDir = Directory(
        '${Directory.systemTemp.path}${Platform.pathSeparator}astracast_duel_engine_${DateTime.now().millisecondsSinceEpoch}',
      );
      final proc = await Process.start(
        browser,
        [
          '--headless=new',
          '--disable-gpu',
          '--mute-audio',
          '--no-first-run',
          '--no-default-browser-check',
          '--no-proxy-server',
          '--disable-background-timer-throttling',
          '--disable-renderer-backgrounding',
          '--disable-backgrounding-occluded-windows',
          '--disable-features=CalculateNativeWinOcclusion',
          '--autoplay-policy=no-user-gesture-required',
          '--window-size=1280,720',
          '--user-data-dir=${profileDir.path}',
          url,
        ],
        runInShell: false,
      );
      _headlessDuelProc = proc;
      unawaited(proc.exitCode.then((_) {
        if (_headlessDuelProc == proc) {
          _headlessDuelProc = null;
        }
      }));
    } catch (_) {}
  }

  void _stopHeadlessDuelRenderer() {
    final proc = _headlessDuelProc;
    _headlessDuelProc = null;
    if (proc != null) {
      try {
        proc.kill();
      } catch (_) {}
    }
  }

  Future<void> _syncDuelSpectatorSubscriptions() async {
    if (!isDuelSpectating || currentRoom == null) return;
    final activeIds = currentRoom!.streams.map((s) => s.streamId).toSet();

    // Unsubscribe removed streams
    for (final sid in duelSpectators.keys.toList()) {
      if (!activeIds.contains(sid)) {
        _duelSubscribingIds.remove(sid);
        await _removeDuelSpectatorSlot(sid);
      }
    }

    // Subscribe to all live streams with `synced: true`, strictly guarded against concurrent
    // async re-entry so overlapping `room.state` bursts never overwrite an active RTCVideoRenderer!
    for (final st in currentRoom!.streams) {
      final sid = st.streamId;
      if (duelSpectators.containsKey(sid) || _duelSubscribingIds.contains(sid)) continue;
      _duelSubscribingIds.add(sid);
      final renderer = RTCVideoRenderer();
      try {
        await renderer.initialize();
      } catch (_) {}

      // Re-check after async await in case user exited spectator mode or stream left
      final stillActive = isDuelSpectating &&
          (currentRoom?.streams.any((x) => x.streamId == sid) ?? false);
      if (!stillActive) {
        _duelSubscribingIds.remove(sid);
        try {
          await renderer.dispose();
        } catch (_) {}
        continue;
      }

      duelSpectators[sid] = DuelSpectatorSlot(
        streamId: sid,
        renderer: renderer,
      );
      _duelSubscribingIds.remove(sid);
      if (_signaling.isConnected) {
        _signaling.send('stream.subscribe', {
          'streamId': sid,
          'synced': true,
        });
      }
    }
    notifyListeners();
  }

  Future<void> _removeDuelSpectatorSlot(String streamId) async {
    final slot = duelSpectators.remove(streamId);
    if (slot == null) return;
    slot.keyframeSafetyTimer?.cancel();
    slot.keyframeSafetyTimer = null;
    if (_signaling.isConnected) {
      _signaling.send('stream.unsubscribe', {'streamId': streamId});
    }
    if (slot.pc != null) {
      try {
        await slot.pc!.close();
      } catch (_) {}
      slot.pc = null;
    }
    if (slot.fallbackStream != null) {
      try {
        await slot.fallbackStream!.dispose();
      } catch (_) {}
      slot.fallbackStream = null;
    }
    slot.audioTrack = null;
    try {
      slot.renderer.srcObject = null;
      await slot.renderer.dispose();
    } catch (_) {}
    _applyDuelSpectatorAudioRouting();
  }

  void triggerDuelAutoSync() {
    if (!_signaling.isConnected) return;
    _signaling.send('duel.command', {'action': 'auto_sync'});
  }

  void setDuelPhase(String phase) {
    if (!_signaling.isConnected) return;
    _signaling.send('duel.update', {'phase': phase.toUpperCase()});
  }

  void focusDuelAudio(String streamId) {
    if (!_signaling.isConnected) return;
    duelState = DuelState(
      phase: duelState.phase,
      song: duelState.song,
      livePlayers: duelState.livePlayers,
      results: duelState.results,
      resultsUntilMs: duelState.resultsUntilMs,
      syncEnabled: duelState.syncEnabled,
      streamDelaysMs: duelState.streamDelaysMs,
      audioFocusId: streamId,
      audioMode: 'SINGLE_FOCUS',
      hostRendererOn: duelState.hostRendererOn,
      hostRendererPeerId: duelState.hostRendererPeerId,
      roundNumber: duelState.roundNumber,
    );
    _applyDuelSpectatorAudioRouting();
    notifyListeners();
    _signaling.send('duel.update', {
      'audioFocusId': streamId,
      'audioMode': 'SINGLE_FOCUS',
    });
  }

  void nudgeDuelStreamDelay(String streamId, int deltaMs) {
    if (!_signaling.isConnected) return;
    final cur = duelState.streamDelaysMs[streamId] ?? 0;
    final next = (cur + deltaMs).clamp(0, 12000);
    final updated = Map<String, int>.from(duelState.streamDelaysMs)..[streamId] = next;
    _signaling.send('stream.sync.set', {'delaysMs': updated});
  }

  void resetDuelDelays() {
    if (!_signaling.isConnected || currentRoom == null) return;
    final zeroed = <String, int>{
      for (final s in currentRoom!.streams) s.streamId: 0,
    };
    _signaling.send('stream.sync.set', {'delaysMs': zeroed});
  }

  void resetDuelRound({bool clearSong = false}) {
    if (!_signaling.isConnected) return;
    _signaling.send('duel.reset', {'clearSong': clearSong});
  }

  /// Opens the host/server-rendered 1080p60 Duel AI Recognition & Sync stage in system browser (Windows).
  Future<bool> openHostDuelRendererInBrowser({bool obs = false}) async {
    final url = duelWebStageUrl(obs: obs);
    if (url.isEmpty) return false;
    try {
      if (Platform.isWindows) {
        await Process.start('cmd', ['/c', 'start', '', url], runInShell: false);
        return true;
      }
    } catch (_) {}
    return false;
  }

  // ===========================================================================
  // Signaling Event Handlers
  // ===========================================================================

  Future<void> _onSignalingMessage(SignalingMessage msg) async {
    switch (msg.type) {
      case 'room.state':
        if (msg.payload is Map<String, dynamic>) {
          final snap = RoomSnapshot.fromJson(msg.payload as Map<String, dynamic>);
          final isNewRoom = currentRoom?.roomCode != snap.roomCode;
          currentRoom = snap;
          if (snap.duelState != null) {
            duelState = snap.duelState!;
          }
          if (isNewRoom || (chatMessages.isEmpty && snap.chatHistory.isNotEmpty)) {
            chatMessages = List<RoomChatMessage>.from(snap.chatHistory);
            if (isNewRoom) unreadChatCount = 0;
          }
          // If the stream we were watching ended, exit viewer cleanly.
          if (watchingStream != null) {
            final stillLive = snap.streams.where((s) => s.streamId == watchingStream!.streamId);
            if (stillLive.isEmpty) {
              await stopWatching();
            } else {
              watchingStream = stillLive.first;
            }
          }
          if (isDuelSpectating) {
            await _syncDuelSpectatorSubscriptions();
          }
          notifyListeners();
        }
        break;

      case 'duel.state':
        if (msg.payload is Map<String, dynamic>) {
          duelState = DuelState.fromJson(msg.payload as Map<String, dynamic>);
          if (isDuelSpectating) {
            _applyDuelSpectatorAudioRouting();
          }
          notifyListeners();
        }
        break;

      case 'duel.notice':
        if (msg.payload is Map<String, dynamic>) {
          final notice = DuelStageNotice.fromJson(msg.payload as Map<String, dynamic>);
          latestDuelNotice = notice;
          _duelNoticeTimer?.cancel();
          _duelNoticeTimer = Timer(const Duration(seconds: 8), () {
            if (latestDuelNotice == notice) {
              latestDuelNotice = null;
              notifyListeners();
            }
          });
          // Deliver via OS-level notification banner / Toast on ALL 3 platforms (Android / iOS / Windows)
          if (Platform.isAndroid || Platform.isIOS || (Platform.isWindows && windowsNotifConsentGranted)) {
            unawaited(MobileCaptureChannel.showDuelNotice(
              id: notice.noticeId,
              title: notice.title,
              body: notice.body,
            ));
          }
          notifyListeners();
        }
        break;

      case 'chat.message':
        if (msg.payload is Map<String, dynamic>) {
          final chat = RoomChatMessage.fromJson(msg.payload as Map<String, dynamic>);
          final exists = chatMessages.any((m) => m.id.isNotEmpty && m.id == chat.id);
          if (!exists) {
            final updated = List<RoomChatMessage>.from(chatMessages)..add(chat);
            if (updated.length > 150) {
              updated.removeRange(0, updated.length - 150);
            }
            chatMessages = updated;
            if (!isChatVisible && chat.senderPeerId != peerId) {
              unreadChatCount += 1;
            }
            notifyListeners();
          }
        }
        break;

      case 'stream.ingest.connected':
        if (msg.payload is Map<String, dynamic>) {
          final sid = msg.payload['streamId'] as String? ?? '';
          if (sid.isNotEmpty && sid == activePublishStreamId && isIosExtensionPublishing) {
            isPublishing = true;
            statusNotice = null;
            unawaited(_iosConfigServer.stop());
            notifyListeners();
          }
        }
        break;

      case 'stream.publish.stopped':
        if (msg.payload is Map<String, dynamic>) {
          final sid = msg.payload['streamId'] as String? ?? '';
          if (sid.isNotEmpty && sid == activePublishStreamId && isIosExtensionPublishing) {
            activePublishStreamId = null;
            isPublishing = false;
            isIosExtensionPublishing = false;
            statusNotice = null;
            publishTelemetry = const StreamTelemetry();
            unawaited(_iosConfigServer.stop());
            notifyListeners();
          }
        }
        break;

      case 'stream.request_keyframe':
        if (isNativeHardwarePublishing) {
          _winCapture.requestKeyframe();
          if (_edgeBridge.isRunning) {
            _edgeBridge.requestKeyframe();
          }
        }
        break;

      case 'webrtc.offer':
        if (msg.payload is Map<String, dynamic>) {
          await _handleIncomingSubscriberOffer(msg.payload as Map<String, dynamic>);
        }
        break;

      case 'webrtc.answer':
        if (msg.payload is Map<String, dynamic>) {
          final map = msg.payload as Map<String, dynamic>;
          if (map['role'] == 'publish') {
            final ansSdp = map['sdp'] as String? ?? '';
            if (_edgeBridge.isRunning) {
              _edgeBridge.setRemoteAnswer(ansSdp);
            } else if (_pubPC != null) {
              await _pubPC!.setRemoteDescription(
                RTCSessionDescription(ansSdp, 'answer'),
              );
            }
          }
        }
        break;

      case 'webrtc.ice':
        if (msg.payload is Map<String, dynamic>) {
          await _handleIncomingIce(msg.payload as Map<String, dynamic>);
        }
        break;

      case 'error':
        if (msg.payload is Map<String, dynamic>) {
          lastError = msg.payload['message']?.toString() ?? '服务端错误';
          notifyListeners();
        }
        break;
    }
  }

  Future<void> _handleIncomingSubscriberOffer(Map<String, dynamic> map) async {
    final streamId = map['streamId'] as String? ?? '';
    final sdp = map['sdp'] as String? ?? '';

    // Route to multi-stream AstroDX Duel Spectator slot if active!
    if (isDuelSpectating && duelSpectators.containsKey(streamId)) {
      await _handleDuelSpectatorOffer(duelSpectators[streamId]!, sdp);
      return;
    }

    if (watchingStream == null || watchingStream!.streamId != streamId) return;

    if (_subPC != null) {
      await _subPC!.close();
      _subPC = null;
    }

    final pc = await createPeerConnection(_rtcConfig());
    _subPC = pc;

    pc.onIceCandidate = (cand) {
      if (cand.candidate == null) return;
      _signaling.send('webrtc.ice', {
        'role': 'subscribe',
        'streamId': streamId,
        'candidate': {
          'candidate': cand.candidate,
          'sdpMid': cand.sdpMid,
          'sdpMLineIndex': cand.sdpMLineIndex,
        },
      });
    };

    pc.onTrack = (event) {
      if (event.track.kind == 'audio') {
        _viewerAudioTrack = event.track;
        _applyViewerAudioState();
        notifyListeners();
      } else if (event.track.kind == 'video' && _renderersReady) {
        if (event.streams.isNotEmpty) {
          remoteRenderer.srcObject = event.streams.first;
        }
        isViewerConnected = true;
        notifyListeners();
      }
    };

    pc.onAddStream = (stream) {
      if (_renderersReady) {
        remoteRenderer.srcObject = stream;
      }
      isViewerConnected = true;
      notifyListeners();
    };

    pc.onConnectionState = (state) {
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        isViewerConnected = true;
        notifyListeners();
      } else if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        isViewerConnected = false;
        notifyListeners();
      }
    };

    await pc.setRemoteDescription(RTCSessionDescription(sdp, 'offer'));
    final answer = await pc.createAnswer();
    String finalAnswerSdp = answer.sdp ?? '';
    try {
      final tunedAnswer = SdpOptimizer.optimizeVideoSdp(
        finalAnswerSdp,
        maxBitrateKbps: watchingStream?.maxBitrateKbps ?? 12000,
      );
      await pc.setLocalDescription(RTCSessionDescription(tunedAnswer, answer.type));
      finalAnswerSdp = tunedAnswer;
    } catch (_) {
      await pc.setLocalDescription(answer);
    }

    _signaling.send('webrtc.answer', {
      'role': 'subscribe',
      'streamId': streamId,
      'type': 'answer',
      'sdp': finalAnswerSdp,
    });
  }

  Future<void> _handleDuelSpectatorOffer(DuelSpectatorSlot slot, String sdp) async {
    final streamId = slot.streamId;
    slot.keyframeSafetyTimer?.cancel();
    slot.remoteDescSet = false;
    slot.pendingIce.clear();
    if (slot.pc != null) {
      try {
        await slot.pc!.close();
      } catch (_) {}
      slot.pc = null;
    }

    final pc = await createPeerConnection(_rtcConfig());
    slot.pc = pc;

    void markConnectedAndRequestKeyframe() {
      if (!slot.connected) {
        slot.connected = true;
        notifyListeners();
      }
      if (_signaling.isConnected) {
        _signaling.send('stream.keyframe', {'streamId': streamId});
      }
      slot.keyframeSafetyTimer?.cancel();
      slot.keyframeSafetyTimer = Timer(const Duration(milliseconds: 900), () {
        if (isDuelSpectating && duelSpectators[streamId] == slot && _signaling.isConnected) {
          _signaling.send('stream.keyframe', {'streamId': streamId});
        }
      });
    }

    pc.onIceCandidate = (cand) {
      if (cand.candidate == null) return;
      _signaling.send('webrtc.ice', {
        'role': 'subscribe',
        'streamId': streamId,
        'candidate': {
          'candidate': cand.candidate,
          'sdpMid': cand.sdpMid,
          'sdpMLineIndex': cand.sdpMLineIndex,
        },
      });
    };

    pc.onTrack = (event) async {
      if (event.track.kind == 'audio') {
        slot.audioTrack = event.track;
        _applyDuelSpectatorAudioRouting();
        notifyListeners();
        return;
      }
      if (event.track.kind != 'video') return;
      if (event.streams.isNotEmpty) {
        slot.renderer.srcObject = event.streams.first;
      } else {
        // Unified Plan fallback when track arrives without an associated MediaStream
        final ms = slot.fallbackStream ?? await createLocalMediaStream('duel_$streamId');
        slot.fallbackStream = ms;
        await ms.addTrack(event.track);
        slot.renderer.srcObject = ms;
      }
      markConnectedAndRequestKeyframe();
    };

    pc.onAddStream = (stream) {
      if (stream.getVideoTracks().isNotEmpty || slot.renderer.srcObject == null) {
        slot.renderer.srcObject = stream;
      }
      markConnectedAndRequestKeyframe();
    };

    pc.onIceConnectionState = (state) {
      if (state == RTCIceConnectionState.RTCIceConnectionStateConnected ||
          state == RTCIceConnectionState.RTCIceConnectionStateCompleted) {
        markConnectedAndRequestKeyframe();
      } else if (state == RTCIceConnectionState.RTCIceConnectionStateFailed) {
        slot.connected = false;
        notifyListeners();
      }
    };

    pc.onConnectionState = (state) {
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        markConnectedAndRequestKeyframe();
      } else if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        slot.connected = false;
        notifyListeners();
      }
    };

    await pc.setRemoteDescription(RTCSessionDescription(sdp, 'offer'));
    slot.remoteDescSet = true;
    for (final c in List<RTCIceCandidate>.from(slot.pendingIce)) {
      try {
        await pc.addCandidate(c);
      } catch (_) {}
    }
    slot.pendingIce.clear();

    final answer = await pc.createAnswer();
    String finalAnswerSdp = answer.sdp ?? '';
    try {
      final tuned = SdpOptimizer.optimizeVideoSdp(finalAnswerSdp, maxBitrateKbps: 12000);
      await pc.setLocalDescription(RTCSessionDescription(tuned, answer.type));
      finalAnswerSdp = tuned;
    } catch (_) {
      await pc.setLocalDescription(answer);
    }

    _signaling.send('webrtc.answer', {
      'role': 'subscribe',
      'streamId': streamId,
      'type': 'answer',
      'sdp': finalAnswerSdp,
    });
  }

  Future<void> _handleIncomingIce(Map<String, dynamic> map) async {
    final role = map['role'] as String? ?? '';
    final streamId = map['streamId'] as String? ?? '';
    final candMap = map['candidate'];
    if (candMap is! Map<String, dynamic>) return;
    final candidateStr = candMap['candidate'] as String?;
    if (candidateStr == null || candidateStr.isEmpty) return;

    final candidate = RTCIceCandidate(
      candidateStr,
      candMap['sdpMid'] as String?,
      (candMap['sdpMLineIndex'] as num?)?.toInt(),
    );

    try {
      if (role == 'publish') {
        if (_edgeBridge.isRunning) {
          _edgeBridge.addIceCandidate(candMap);
        } else if (_pubPC != null) {
          await _pubPC!.addCandidate(candidate);
        }
      } else if (role == 'subscribe') {
        if (isDuelSpectating && duelSpectators.containsKey(streamId)) {
          final slot = duelSpectators[streamId]!;
          if (slot.pc != null && slot.remoteDescSet) {
            await slot.pc!.addCandidate(candidate);
          } else {
            slot.pendingIce.add(candidate);
          }
        } else if (_subPC != null) {
          await _subPC!.addCandidate(candidate);
        }
      }
    } catch (_) {}
  }

  // ===========================================================================
  // Real-time 1080p60 Telemetry Polling
  // ===========================================================================

  Future<void> _pollTelemetry() async {
    bool changed = false;

    if (isPublishing && isIosExtensionPublishing) {
      publishTelemetry = StreamTelemetry(
        width: publishTelemetry.width,
        height: publishTelemetry.height,
        fps: publishTelemetry.fps,
        bitrateKbps: publishTelemetry.bitrateKbps,
        rttMs: _signaling.rttMs,
        codec: 'H264',
        encoderName: 'ReplayKit VideoToolbox',
        isHardware: true,
      );
      changed = true;
    } else if (isPublishing && isNativeHardwarePublishing) {
      final st = _winCapture.getStats();
      if (st != null) {
        publishTelemetry = StreamTelemetry(
          width: st.width,
          height: st.height,
          fps: st.fps,
          bitrateKbps: st.bitrateKbps,
          rttMs: _signaling.rttMs,
          encodeMs: st.avgEncodeMs,
          codec: 'H264',
          encoderName: st.encoderName,
          isHardware: st.isHardware,
        );
        changed = true;
      }
    } else if (isPublishing && _pubPC != null) {
      try {
        final reports = await _pubPC!.getStats();
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        for (final r in reports) {
          if (r.type == 'outbound-rtp' && r.values['kind'] == 'video') {
            final bytes = (r.values['bytesSent'] as num?)?.toInt() ?? 0;
            final fps = (r.values['framesPerSecond'] as num?)?.toDouble() ?? 0;
            final w = (r.values['frameWidth'] as num?)?.toInt() ?? selectedPreset.width;
            final h = (r.values['frameHeight'] as num?)?.toInt() ?? selectedPreset.height;
            double kbps = publishTelemetry.bitrateKbps;
            if (_prevPubStatsTs > 0 && nowMs > _prevPubStatsTs && bytes >= _prevPubBytes) {
              kbps = ((bytes - _prevPubBytes) * 8.0) / (nowMs - _prevPubStatsTs);
            }
            _prevPubBytes = bytes;
            _prevPubStatsTs = nowMs;
            publishTelemetry = StreamTelemetry(
              width: w,
              height: h,
              fps: fps,
              bitrateKbps: kbps,
              rttMs: _signaling.rttMs,
              codec: 'H264',
              encoderName: Platform.isIOS
                  ? 'VideoToolbox'
                  : (Platform.isAndroid ? 'MediaCodec' : 'WebRTC'),
              isHardware: true,
            );
            changed = true;
          }
        }
      } catch (_) {}
    }

    if (watchingStream != null && _subPC != null) {
      try {
        final reports = await _subPC!.getStats();
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        int rttMs = _signaling.rttMs;
        for (final r in reports) {
          if (r.type == 'candidate-pair' && r.values['state'] == 'succeeded') {
            final rttSec = (r.values['currentRoundTripTime'] as num?)?.toDouble();
            if (rttSec != null && rttSec > 0) {
              rttMs = (rttSec * 1000).round();
            }
          }
        }
        for (final r in reports) {
          if (r.type == 'inbound-rtp' && r.values['kind'] == 'video') {
            final bytes = (r.values['bytesReceived'] as num?)?.toInt() ?? 0;
            final fps = (r.values['framesPerSecond'] as num?)?.toDouble() ?? 0;
            final w = (r.values['frameWidth'] as num?)?.toInt() ?? watchingStream!.width;
            final h = (r.values['frameHeight'] as num?)?.toInt() ?? watchingStream!.height;
            final lost = (r.values['packetsLost'] as num?)?.toInt() ?? 0;
            double kbps = viewerTelemetry.bitrateKbps;
            if (_prevSubStatsTs > 0 && nowMs > _prevSubStatsTs && bytes >= _prevSubBytes) {
              kbps = ((bytes - _prevSubBytes) * 8.0) / (nowMs - _prevSubStatsTs);
            }
            _prevSubBytes = bytes;
            _prevSubStatsTs = nowMs;
            viewerTelemetry = StreamTelemetry(
              width: w,
              height: h,
              fps: fps,
              bitrateKbps: kbps,
              rttMs: rttMs,
              packetsLost: lost,
              codec: watchingStream?.codec ?? 'H264',
              encoderName: watchingStream?.encoderName ?? '',
              isHardware: true,
            );
            changed = true;
          }
        }
      } catch (_) {}
    }

    if (changed) notifyListeners();
  }

  Map<String, dynamic> _rtcConfig() {
    final servers = _iceServers.isNotEmpty
        ? _iceServers.map((e) => e.toRtcMap()).toList()
        : [
            {'urls': ['stun:stun.l.google.com:19302']},
          ];
    return {
      'iceServers': servers,
      'sdpSemantics': 'unified-plan',
    };
  }

  void _handleUnexpectedDisconnect() {
    if (isIosExtensionPublishing) {
      // Do NOT send Darwin stop notification to AstraBroadcastExtension!
      // When iOS suspends the main Flutter app while the user plays another app/game,
      // the detached ReplayKit extension continues streaming directly to astracast-core.
      unawaited(_iosConfigServer.stop());
      activePublishStreamId = null;
      isPublishing = false;
      isIosExtensionPublishing = false;
      unawaited(stopWatching());
      currentRoom = null;
      connectionState = AstraConnectionState.disconnected;
      lastError = '主 App 后台挂起已断开信令，系统录屏扩展仍在后台继续推流（可在顶部状态栏或控制中心停止）';
      notifyListeners();
      return;
    }
    unawaited(stopScreenShare());
    unawaited(stopWatching());
    unawaited(exitDuelSpectatorMode());
    _stopHeadlessDuelRenderer();
    currentRoom = null;
    duelState = const DuelState();
    clearDuelNotice();
    chatMessages = const [];
    unreadChatCount = 0;
    connectionState = AstraConnectionState.disconnected;
    lastError = '与星域主机的连接已断开';
    notifyListeners();
  }

  @override
  void notifyListeners() {
    if (!_disposed) {
      super.notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _duelNoticeTimer?.cancel();
    _statsTimer?.cancel();
    _sigSub?.cancel();
    _connSub?.cancel();
    _radarSub?.cancel();
    unawaited(_lanRadar.dispose());
    unawaited(stopScreenShare());
    unawaited(stopWatching());
    unawaited(exitDuelSpectatorMode());
    _stopHeadlessDuelRenderer();
    unawaited(_signaling.dispose());
    unawaited(_hostManager.stopHost());
    if (_renderersReady) {
      remoteRenderer.dispose();
      localPreviewRenderer.dispose();
    }
    super.dispose();
  }
}
