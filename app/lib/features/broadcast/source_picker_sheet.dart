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
    await controller.refreshWebRtcDesktopSources();
  }
  if (!context.mounted) return;
  final isWide = MediaQuery.sizeOf(context).width >= 760;

  if (isWide) {
    await showDialog<void>(
      context: context,
      barrierColor: const Color(0xAA02040D),
      builder: (_) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680, maxHeight: 700),
          child: _BroadcastPickerContent(controller: controller),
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
  CaptureSourceInfo? _selectedWinSource;
  DesktopCapturerSource? _selectedDesktopSource;

  @override
  void initState() {
    super.initState();
    _preset = widget.controller.selectedPreset;
    _useNativeWin = widget.controller.preferNativeWinCapture &&
        widget.controller.isWindowsNativeAvailable &&
        widget.controller.isConnectedToLocalHost;
    _syncDefaultSelections();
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

  @override
  Widget build(BuildContext context) {
    final canUseNativeWin = Platform.isWindows &&
        widget.controller.isWindowsNativeAvailable &&
        widget.controller.isConnectedToLocalHost;
    final activeNative = _useNativeWin && canUseNativeWin;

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
      backgroundColor: const Color(0xE80C122A),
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
                        '硬件加速低延迟编码，支持多端同时超清观星',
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
            const SizedBox(height: 18),

            // Quality Presets
            const Text(
              '选择画质与帧率档位',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: AstraColors.starlightCyan,
              ),
            ),
            const SizedBox(height: 10),
            GridView.count(
              crossAxisCount: MediaQuery.sizeOf(context).width >= 560 ? 2 : 1,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              crossAxisSpacing: 10,
              mainAxisSpacing: 10,
              childAspectRatio: MediaQuery.sizeOf(context).width >= 560 ? 2.75 : 3.6,
              children: QualityPreset.values.map((p) {
                final selected = p == _preset;
                return InkWell(
                  onTap: () => setState(() => _preset = p),
                  borderRadius: BorderRadius.circular(14),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      color: selected
                          ? AstraColors.starlightCyan.withValues(alpha: 0.14)
                          : const Color(0x66090E22),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: selected
                            ? AstraColors.starlightCyan
                            : AstraColors.borderSubtle,
                        width: selected ? 1.5 : 1.0,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Row(
                          children: [
                            Text(
                              p.title,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: selected
                                    ? AstraColors.starlightCyan
                                    : AstraColors.stardustPrimary,
                              ),
                            ),
                            const Spacer(),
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
                        const SizedBox(height: 3),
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
              }).toList(),
            ),
            const SizedBox(height: 16),

            // Platform-specific Hardware Engine Section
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
                                ? '已就绪 · 1080p60 硬件编码 ~1.8ms 极低 CPU 占用'
                                : (widget.controller.isConnectedToLocalHost
                                    ? '未加载 astracast_capture.dll，使用标准 WebRTC 60fps 采集'
                                    : '云端中继模式使用标准 WebRTC 60fps 推流，支持任意显示器与窗口'),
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
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 200),
                child: activeNative
                    ? ListView(
                        shrinkWrap: true,
                        children: [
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
                        ],
                      )
                    : ListView(
                        shrinkWrap: true,
                        children: [
                          for (final src in [...rtcScreens, ...rtcWindows])
                            _SourceTile(
                              title: src.name.trim().isNotEmpty
                                  ? src.name.trim()
                                  : (src.type == SourceType.Screen ? '整个显示器 (${src.id})' : '窗口 (${src.id})'),
                              badge: src.type == SourceType.Screen ? '显示器' : '窗口',
                              isWindow: src.type == SourceType.Window,
                              selected: _selectedDesktopSource?.id == src.id,
                              onTap: () => setState(() => _selectedDesktopSource = src),
                            ),
                        ],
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
                            ? 'iOS 将通过 ReplayKit 系统广播扩展与 VideoToolbox 硬件编码器共享全屏画面，点击下方按钮后请在系统弹窗确认「开始直播」。'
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

            const SizedBox(height: 20),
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
