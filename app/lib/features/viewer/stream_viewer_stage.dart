import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../core/models/astra_models.dart';
import '../../core/rtc/astracast_controller.dart';
import '../../theme/astra_theme.dart';
import '../../theme/astra_widgets.dart';

/// 1080p60 Hardware-Decoded Cinema Video Stage with pinch-to-zoom & auto-hiding cosmic HUD.
class StreamViewerStage extends StatefulWidget {
  const StreamViewerStage({
    super.key,
    required this.controller,
    required this.stream,
    this.isFullScreenRoute = false,
  });

  final AstraCastController controller;
  final StreamInfo stream;
  final bool isFullScreenRoute;

  @override
  State<StreamViewerStage> createState() => _StreamViewerStageState();
}

class _StreamViewerStageState extends State<StreamViewerStage> {
  final TransformationController _zoomCtrl = TransformationController();
  bool _showHud = true;
  bool _fillMode = false;
  bool _landscapeLocked = false;
  Timer? _hideTimer;

  @override
  void initState() {
    super.initState();
    _bumpHud();
  }

  void _bumpHud() {
    _hideTimer?.cancel();
    if (!_showHud && mounted) {
      setState(() => _showHud = true);
    }
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _showHud = false);
    });
  }

  Future<void> _toggleMobileLandscape() async {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    setState(() => _landscapeLocked = !_landscapeLocked);
    if (_landscapeLocked) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    } else {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _zoomCtrl.dispose();
    if (_landscapeLocked && (Platform.isAndroid || Platform.isIOS)) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isMobile = Platform.isAndroid || Platform.isIOS;
    final tel = widget.controller.viewerTelemetry;

    return MouseRegion(
      onHover: (_) => _bumpHud(),
      child: GestureDetector(
        onTap: () {
          if (_showHud) {
            _hideTimer?.cancel();
            setState(() => _showHud = false);
          } else {
            _bumpHud();
          }
        },
        child: Container(
          decoration: BoxDecoration(
            color: const Color(0xFF02030A),
            borderRadius: BorderRadius.circular(widget.isFullScreenRoute ? 0 : 20),
            border: widget.isFullScreenRoute
                ? null
                : Border.all(color: AstraColors.borderGlow),
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Pinch-to-zoom & pan hardware-accelerated WebRTC video texture
              InteractiveViewer(
                transformationController: _zoomCtrl,
                minScale: 1.0,
                maxScale: 4.5,
                child: Center(
                  child: RTCVideoView(
                    widget.controller.remoteRenderer,
                    objectFit: _fillMode
                        ? RTCVideoViewObjectFit.RTCVideoViewObjectFitCover
                        : RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
                    filterQuality: FilterQuality.medium,
                  ),
                ),
              ),

              // Connecting orbital spinner before first IDR frame arrives
              if (!widget.controller.isViewerConnected)
                Center(
                  child: NebulaGlassCard(
                    padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 22),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(
                          width: 34,
                          height: 34,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.6,
                            color: AstraColors.starlightCyan,
                          ),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          '正在锁定 ${widget.stream.publisherName} 的超清星流...',
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: AstraColors.stardustPrimary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${widget.stream.width}x${widget.stream.height} @ ${widget.stream.fps}fps · ${widget.stream.codec}',
                          style: const TextStyle(
                            fontSize: 12,
                            color: AstraColors.stardustSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

              // Top floating HUD: streamer identity + real-time FPS/bitrate/RTT pill
              AnimatedOpacity(
                duration: const Duration(milliseconds: 220),
                opacity: _showHud ? 1.0 : 0.0,
                child: IgnorePointer(
                  ignoring: !_showHud,
                  child: Container(
                    alignment: Alignment.topCenter,
                    padding: EdgeInsets.fromLTRB(
                      16,
                      widget.isFullScreenRoute ? 18 : 14,
                      16,
                      14,
                    ),
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0xCC040614), Colors.transparent],
                        stops: [0.0, 0.25],
                      ),
                    ),
                    child: Row(
                      children: [
                        if (widget.isFullScreenRoute) ...[
                          IconButton.filledTonal(
                            onPressed: () {
                              widget.controller.stopWatching();
                              Navigator.of(context).maybePop();
                            },
                            style: IconButton.styleFrom(
                              backgroundColor: const Color(0xAA0C132D),
                              foregroundColor: AstraColors.stardustPrimary,
                            ),
                            icon: const Icon(Icons.arrow_back_rounded),
                          ),
                          const SizedBox(width: 10),
                        ],
                        OrbitalPulseAvatar(
                          platform: widget.stream.publisherPlatform,
                          isLive: true,
                          size: 36,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.stream.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                  color: AstraColors.stardustPrimary,
                                ),
                              ),
                              Text(
                                '${widget.stream.publisherName} · ${widget.stream.viewerCount} 人正在观星',
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  color: AstraColors.stardustSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        TelemetryPill(telemetry: tel, compact: isMobile),
                      ],
                    ),
                  ),
                ),
              ),

              // Bottom floating glass control dock
              AnimatedOpacity(
                duration: const Duration(milliseconds: 220),
                opacity: _showHud ? 1.0 : 0.0,
                child: IgnorePointer(
                  ignoring: !_showHud,
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 18, left: 16, right: 16),
                      child: NebulaGlassCard(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                        borderRadius: 999,
                        blurSigma: 18,
                        backgroundColor: const Color(0xCC0C132E),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _DockIconButton(
                              icon: widget.controller.viewerAudioEnabled
                                  ? Icons.volume_up_rounded
                                  : Icons.volume_off_rounded,
                              tooltip: widget.controller.watchingStreamHasAudio
                                  ? (widget.controller.viewerAudioEnabled ? '关闭共享音频' : '开启共享音频')
                                  : '当前投映未携带音频（可点击预设开关）',
                              color: widget.controller.watchingStreamHasAudio &&
                                      widget.controller.viewerAudioEnabled
                                  ? AstraColors.emeraldSignal
                                  : AstraColors.stardustMuted,
                              onPressed: () {
                                _bumpHud();
                                widget.controller.toggleViewerAudio();
                              },
                            ),
                            _DockIconButton(
                              icon: _fillMode
                                  ? Icons.fit_screen_rounded
                                  : Icons.aspect_ratio_rounded,
                              tooltip: _fillMode ? '完整显示画面' : '铺满屏幕',
                              onPressed: () {
                                _bumpHud();
                                setState(() => _fillMode = !_fillMode);
                              },
                            ),
                            _DockIconButton(
                              icon: Icons.center_focus_strong_rounded,
                              tooltip: '重置缩放 (双指可放大 4x)',
                              onPressed: () {
                                _bumpHud();
                                _zoomCtrl.value = Matrix4.identity();
                              },
                            ),
                            _DockIconButton(
                              icon: Icons.bolt_rounded,
                              tooltip: '立即刷新关键帧 (IDR)',
                              color: AstraColors.starlightCyan,
                              onPressed: () {
                                _bumpHud();
                                widget.controller.requestViewerKeyframe();
                              },
                            ),
                            if (isMobile)
                              _DockIconButton(
                                icon: _landscapeLocked
                                    ? Icons.screen_lock_portrait_rounded
                                    : Icons.screen_rotation_rounded,
                                tooltip: _landscapeLocked ? '退出横屏' : '横屏全屏观看',
                                onPressed: () {
                                  _bumpHud();
                                  _toggleMobileLandscape();
                                },
                              ),
                            const SizedBox(width: 6),
                            AstraGradientButton(
                              label: '结束观看',
                              icon: Icons.stop_circle_outlined,
                              destructive: true,
                              compact: true,
                              onPressed: () {
                                widget.controller.stopWatching();
                                if (widget.isFullScreenRoute) {
                                  Navigator.of(context).maybePop();
                                }
                              },
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DockIconButton extends StatelessWidget {
  const _DockIconButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.color,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: IconButton(
        onPressed: onPressed,
        icon: Icon(icon, size: 20, color: color ?? AstraColors.stardustPrimary),
        visualDensity: VisualDensity.compact,
      ),
    );
  }
}
