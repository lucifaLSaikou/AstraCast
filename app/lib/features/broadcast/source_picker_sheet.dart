import 'dart:io';

import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/astra_models.dart';
import '../../core/rtc/astracast_controller.dart';
import '../../theme/astra_theme.dart';
import '../../theme/astra_widgets.dart';

/// Shows the AstraCast cosmic screen-share configuration modal on Windows, Android, and iOS.
Future<void> showAstraBroadcastPicker(
  BuildContext context,
  AstraCastController controller,
) async {
  if (Platform.isWindows) {
    controller.refreshWindowsSources();
  }
  final screenSize = MediaQuery.sizeOf(context);
  final isWide = screenSize.width >= 760;

  if (isWide) {
    final dialogW = (screenSize.width - 48).clamp(360.0, 680.0);
    final dialogMaxH = (screenSize.height - 48).clamp(420.0, 720.0);
    await showDialog<void>(
      context: context,
      barrierColor: const Color(0xAA02040D),
      builder: (_) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(24),
        child: SizedBox(
          width: dialogW,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: dialogMaxH),
            child: _BroadcastPickerContent(controller: controller),
          ),
        ),
      ),
    );
  } else {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => Padding(
        padding: const EdgeInsets.only(top: 48),
        child: _BroadcastPickerContent(controller: controller),
      ),
    );
  }
}

class _BroadcastPickerContent extends StatefulWidget {
  const _BroadcastPickerContent({required this.controller});

  final AstraCastController controller;

  @override
  State<_BroadcastPickerContent> createState() => _BroadcastPickerContentState();
}

class _BroadcastPickerContentState extends State<_BroadcastPickerContent> {
  late QualityPreset _preset;
  late bool _useNativeWin;
  late bool _captureAudio;
  CaptureSourceInfo? _selectedWinSource;
  DesktopCapturerSource? _selectedDesktopSource;

  @override
  void initState() {
    super.initState();
    // When connected to a remote cloud relay, suggest relay-friendly preset if currently on 12Mbps Ultra.
    final current = widget.controller.selectedPreset;
    _preset = (!widget.controller.isConnectedToLocalHost && current == QualityPreset.ultra)
        ? QualityPreset.relaySmooth
        : current;
    _useNativeWin = widget.controller.preferNativeWinCapture &&
        widget.controller.canUseWindowsNativeAnywhere;
    _captureAudio = widget.controller.captureAudio;
    _syncDefaultSelections();
    if (Platform.isWindows && !_useNativeWin) {
      // Only enumerate flutter_webrtc sources when native DXGI+NVENC pipeline is disabled.
      widget.controller.refreshWebRtcDesktopSources().then((_) {
        if (mounted) {
          setState(() => _syncDefaultSelections());
        }
      });
    }
  }

  void _syncDefaultSelections() {
    final list = widget.controller.winSources;
    if (list.isNotEmpty && _selectedWinSource == null) {
      _selectedWinSource = list.firstWhere(
        (s) => !s.isWindow && s.isPrimary,
        orElse: () => list.first,
      );
    }
    final webList = widget.controller.webRtcDesktopSources;
    if (webList.isNotEmpty && _selectedDesktopSource == null) {
      _selectedDesktopSource = webList.firstWhere(
        (s) => s.type == SourceType.Screen,
        orElse: () => webList.first,
      );
    }
  }

  Future<void> _refreshAllSources() async {
    widget.controller.refreshWindowsSources();
    await widget.controller.refreshWebRtcDesktopSources();
    if (mounted) {
      setState(() => _syncDefaultSelections());
    }
  }

  Widget _buildPresetGrid(bool twoColumns) {
    final presets = QualityPreset.values;
    if (!twoColumns) {
      return Column(
        children: [
          for (int i = 0; i < presets.length; i++) ...[
            _buildPresetCard(presets[i]),
            if (i != presets.length - 1) const SizedBox(height: 8),
          ],
        ],
      );
    }

    final rows = <Widget>[];
    for (int i = 0; i < presets.length; i += 2) {
      rows.add(
        Row(
          children: [
            Expanded(child: _buildPresetCard(presets[i])),
            const SizedBox(width: 10),
            Expanded(
              child: i + 1 < presets.length
                  ? _buildPresetCard(presets[i + 1])
                  : const SizedBox.shrink(),
            ),
          ],
        ),
      );
      if (i + 2 < presets.length) {
        rows.add(const SizedBox(height: 10));
      }
    }
    return Column(children: rows);
  }

  Widget _buildPresetCard(QualityPreset p) {
    final selected = p == _preset;
    return InkWell(
      onTap: () => setState(() => _preset = p),
      borderRadius: BorderRadius.circular(14),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        decoration: BoxDecoration(
          color: selected
              ? AstraColors.starlightCyan.withValues(alpha: 0.14)
              : const Color(0x66090E22),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? AstraColors.starlightCyan : AstraColors.borderSubtle,
            width: selected ? 1.5 : 1.0,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Flexible(
                  child: Text(
                    p.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: selected
                          ? AstraColors.starlightCyan
                          : AstraColors.stardustPrimary,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  p.subtitle,
                  style: AstraTheme.telemetryStyle.copyWith(
                    fontSize: 11,
                    color: selected
                        ? AstraColors.supernovaGold
                        : AstraColors.stardustSecondary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              p.description,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11,
                color: AstraColors.stardustMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final canUseNativeWin = widget.controller.canUseWindowsNativeAnywhere;
    final activeNative = _useNativeWin && canUseNativeWin;
    final twoCols = MediaQuery.sizeOf(context).width >= 580;

    final monitors = widget.controller.winSources.where((s) => !s.isWindow).toList();
    final windows = widget.controller.winSources.where((s) => s.isWindow).toList();
    final rtcScreens = widget.controller.webRtcDesktopSources
        .where((s) => s.type == SourceType.Screen)
        .toList();
    final rtcWindows = widget.controller.webRtcDesktopSources
        .where((s) => s.type == SourceType.Window)
        .toList();

    return NebulaGlassCard(
      borderRadius: 24,
      blurSigma: 22,
      backgroundColor: const Color(0xEB0C122A),
      padding: const EdgeInsets.all(22),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    gradient: AstraColors.starlightGradient,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Icon(
                    Icons.screen_share_rounded,
                    color: AstraColors.abyssVoid,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '开启星穹屏幕投映',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          color: AstraColors.stardustPrimary,
                        ),
                      ),
                      Text(
                        '硬件加速低延迟编码，自动适配局域网与公网带宽',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: AstraColors.stardustSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded, color: AstraColors.stardustSecondary),
                ),
              ],
            ),
            const SizedBox(height: 16),

            // Quality Presets (pure Column/Row — never triggers RenderViewport intrinsic crash in Dialog!)
            Row(
              children: [
                const Text(
                  '选择画质与帧率档位',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: AstraColors.starlightCyan,
                  ),
                ),
                const Spacer(),
                if (!widget.controller.isConnectedToLocalHost)
                  const Text(
                    '云端中继推荐「云端丝滑」或「量子流畅」',
                    style: TextStyle(fontSize: 11, color: AstraColors.supernovaGold),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            _buildPresetGrid(twoCols),
            const SizedBox(height: 16),

            if (Platform.isWindows) ...[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: const Color(0x660D1533),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AstraColors.borderSubtle),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.memory_rounded,
                      size: 20,
                      color: activeNative
                          ? AstraColors.emeraldSignal
                          : AstraColors.starlightCyan,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            activeNative
                                ? 'Windows 原生 DXGI + NVENC/MFT 硬件编码直推'
                                : 'Windows 标准 WebRTC 60fps 桌面推流',
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: AstraColors.stardustPrimary,
                            ),
                          ),
                          Text(
                            canUseNativeWin
                                ? '已就绪 · 本地主机与云端中继均走 DXGI + NVENC (~1.8ms 极低 CPU 占用)'
                                : '未加载 astracast_capture.dll，使用标准 WebRTC 60fps 采集',
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: AstraColors.stardustSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Switch(
                      value: activeNative,
                      activeThumbColor: AstraColors.starlightCyan,
                      onChanged: canUseNativeWin
                          ? (v) => setState(() => _useNativeWin = v)
                          : null,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  const Text(
                    '选择投映画面源（显示器 / 窗口）',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: AstraColors.starlightCyan,
                    ),
                  ),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: _refreshAllSources,
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('刷新列表'),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              // Use SingleChildScrollView + Column (never ListView inside Dialog!)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 200),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: activeNative
                        ? [
                            for (final src in [...monitors, ...windows])
                              _SourceTile(
                                title: src.name,
                                badge: '${src.width}×${src.height}',
                                isWindow: src.isWindow,
                                selected: _selectedWinSource == src ||
                                    (_selectedWinSource != null &&
                                        _selectedWinSource!.isWindow == src.isWindow &&
                                        _selectedWinSource!.hwnd == src.hwnd &&
                                        _selectedWinSource!.adapterIndex == src.adapterIndex &&
                                        _selectedWinSource!.outputIndex == src.outputIndex),
                                onTap: () => setState(() => _selectedWinSource = src),
                              ),
                            if (monitors.isEmpty && windows.isEmpty)
                              const Padding(
                                padding: EdgeInsets.all(12),
                                child: Text(
                                  '未检测到画面源，请点击右上角刷新列表',
                                  style: TextStyle(fontSize: 12, color: AstraColors.stardustMuted),
                                ),
                              ),
                          ]
                        : [
                            for (final src in [...rtcScreens, ...rtcWindows])
                              _SourceTile(
                                title: src.name.trim().isNotEmpty
                                    ? src.name.trim()
                                    : (src.type == SourceType.Screen
                                        ? '整个显示器 (${src.id})'
                                        : '窗口 (${src.id})'),
                                badge: src.type == SourceType.Screen ? '显示器' : '窗口',
                                isWindow: src.type == SourceType.Window,
                                selected: _selectedDesktopSource?.id == src.id,
                                onTap: () => setState(() => _selectedDesktopSource = src),
                              ),
                            if (rtcScreens.isEmpty && rtcWindows.isEmpty)
                              const Padding(
                                padding: EdgeInsets.all(12),
                                child: Text(
                                  '正在等待桌面源枚举，请点击刷新列表',
                                  style: TextStyle(fontSize: 12, color: AstraColors.stardustMuted),
                                ),
                              ),
                          ],
                  ),
                ),
              ),
            ] else ...[
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0x660D1533),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AstraColors.borderSubtle),
                ),
                child: Row(
                  children: [
                    Icon(
                      Platform.isIOS
                          ? Icons.phone_iphone_rounded
                          : Icons.phone_android_rounded,
                      color: AstraColors.starlightCyan,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        Platform.isIOS
                            ? 'iOS 将弹出系统「屏幕直播」面板，点击「开始直播」后即可自由切出到任意其他 App 或游戏，扩展进程通过 VideoToolbox 硬件 H.264 独立直推至主机（免 App Group，支持免费 Apple ID 侧载）。'
                            : 'Android 将先弹出系统录屏授权确认（请点击「立即开始」），随后自动启动前台保活服务与 MediaCodec 硬件编码器。',
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: AstraColors.stardustSecondary,
                          height: 1.45,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0x660D1533),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: _captureAudio
                      ? AstraColors.emeraldSignal.withValues(alpha: 0.5)
                      : AstraColors.borderSubtle,
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    _captureAudio ? Icons.volume_up_rounded : Icons.volume_off_rounded,
                    size: 20,
                    color: _captureAudio ? AstraColors.emeraldSignal : AstraColors.stardustMuted,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          '同步共享游戏 / 系统音频',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: AstraColors.stardustPrimary,
                          ),
                        ),
                        Text(
                          Platform.isIOS
                              ? '通过 ReplayKit 内部音频轨与画面同步推送（不包含麦克风）'
                              : (Platform.isAndroid
                                  ? '通过 AudioPlaybackCapture 内录游戏音频并硬件编码同步推送'
                                  : '通过 Windows WASAPI Loopback 捕获 48kHz 立体声游戏音频'),
                          style: const TextStyle(
                            fontSize: 11.2,
                            color: AstraColors.stardustSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Switch(
                    value: _captureAudio,
                    activeThumbColor: AstraColors.emeraldSignal,
                    onChanged: (v) => setState(() => _captureAudio = v),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('取消'),
                ),
                const SizedBox(width: 10),
                AstraGradientButton(
                  label: '立即开启星穹投映',
                  icon: Icons.rocket_launch_rounded,
                  onPressed: () {
                    Navigator.of(context).pop();
                    widget.controller.startScreenShare(
                      preset: _preset,
                      windowsSource: _selectedWinSource,
                      desktopSource: _selectedDesktopSource,
                      forceUseNativeWindows: activeNative,
                      withAudio: _captureAudio,
                    );
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SourceTile extends StatelessWidget {
  const _SourceTile({
    required this.title,
    required this.badge,
    required this.isWindow,
    required this.selected,
    required this.onTap,
  });

  final String title;
  final String badge;
  final bool isWindow;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: selected
                ? AstraColors.pulsarViolet.withValues(alpha: 0.22)
                : const Color(0x55080D20),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? AstraColors.pulsarViolet : AstraColors.borderSubtle,
            ),
          ),
          child: Row(
            children: [
              Icon(
                isWindow ? Icons.web_asset_rounded : Icons.monitor_rounded,
                size: 18,
                color: selected
                    ? AstraColors.starlightCyan
                    : AstraColors.stardustSecondary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AstraColors.stardustPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: const Color(0x88131E40),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  badge,
                  style: AstraTheme.telemetryStyle.copyWith(fontSize: 11),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
