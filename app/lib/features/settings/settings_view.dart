import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../core/models/astra_models.dart';
import '../../core/rtc/astracast_controller.dart';
import '../../theme/astra_theme.dart';
import '../../theme/astra_widgets.dart';

class AstraSettingsSheet extends StatefulWidget {
  const AstraSettingsSheet({super.key, required this.controller});

  final AstraCastController controller;

  @override
  State<AstraSettingsSheet> createState() => _AstraSettingsSheetState();
}

class _AstraSettingsSheetState extends State<AstraSettingsSheet> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _relayCtrl;
  late QualityPreset _preset;
  late bool _ecoShader;
  late bool _preferNativeWin;
  late bool _captureAudio;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.controller.displayName);
    _relayCtrl = TextEditingController(text: widget.controller.savedRelayAddress);
    _preset = widget.controller.selectedPreset;
    _ecoShader = widget.controller.ecoShaderMode;
    _preferNativeWin = widget.controller.preferNativeWinCapture;
    _captureAudio = widget.controller.captureAudio;
    widget.controller.refreshNotificationPermission();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _relayCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    await widget.controller.updatePreferences(
      newDisplayName: _nameCtrl.text,
      newPreset: _preset,
      newRelayAddress: _relayCtrl.text,
      newEcoShaderMode: _ecoShader,
      newPreferNativeWin: _preferNativeWin,
      newCaptureAudio: _captureAudio,
    );
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return NebulaGlassCard(
      borderRadius: 24,
      blurSigma: 22,
      backgroundColor: const Color(0xEB0B1128),
      padding: const EdgeInsets.all(22),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.tune_rounded, color: AstraColors.starlightCyan),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    '星穹实验室设置',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: AstraColors.stardustPrimary,
                    ),
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded, color: AstraColors.stardustSecondary),
                ),
              ],
            ),
            const SizedBox(height: 16),

            TextField(
              controller: _nameCtrl,
              decoration: const InputDecoration(
                labelText: '星航员代号（房间内显示名称）',
                prefixIcon: Icon(Icons.badge_outlined, color: AstraColors.starlightCyan),
              ),
            ),
            const SizedBox(height: 14),

            TextField(
              controller: _relayCtrl,
              decoration: const InputDecoration(
                labelText: '默认独立中继 SFU 服务器地址（可选）',
                hintText: '例如：relay.example.com:7788',
                prefixIcon: Icon(Icons.dns_rounded, color: AstraColors.pulsarViolet),
              ),
            ),
            const SizedBox(height: 16),

            const Text(
              '默认共享画质预设',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: AstraColors.starlightCyan,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: QualityPreset.values.map((p) {
                final sel = p == _preset;
                return ChoiceChip(
                  label: Text('${p.title} (${p.subtitle})'),
                  selected: sel,
                  selectedColor: AstraColors.starlightCyan.withValues(alpha: 0.22),
                  side: BorderSide(
                    color: sel ? AstraColors.starlightCyan : AstraColors.borderSubtle,
                  ),
                  labelStyle: TextStyle(
                    fontSize: 12,
                    color: sel ? AstraColors.starlightCyan : AstraColors.stardustSecondary,
                    fontWeight: sel ? FontWeight.w700 : FontWeight.w500,
                  ),
                  onSelected: (_) => setState(() => _preset = p),
                );
              }).toList(),
            ),
            const SizedBox(height: 16),

            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              activeThumbColor: AstraColors.starlightCyan,
              title: const Text(
                '观影/共享时自动休眠星空背景 Shader（推荐）',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
              ),
              subtitle: const Text(
                '在 1080p60 推流或观看时冻结星云着色器动画，把 100% GPU 留给编解码',
                style: TextStyle(fontSize: 12, color: AstraColors.stardustSecondary),
              ),
              value: _ecoShader,
              onChanged: (v) => setState(() => _ecoShader = v),
            ),

            if (Platform.isWindows) ...[
              const Divider(height: 20),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                activeThumbColor: AstraColors.emeraldSignal,
                title: const Text(
                  'Windows 优先启用 DXGI + NVENC/MFT 原生硬编引擎',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  widget.controller.isWindowsNativeAvailable
                      ? '已检测到 astracast_capture.dll（枚举到 ${widget.controller.winSources.length} 个屏幕/窗口源）'
                      : '未在运行目录检测到 astracast_capture.dll，将回退至标准 WebRTC',
                  style: const TextStyle(fontSize: 12, color: AstraColors.stardustSecondary),
                ),
                value: _preferNativeWin,
                onChanged: (v) => setState(() => _preferNativeWin = v),
              ),
            ],

            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              activeThumbColor: AstraColors.emeraldSignal,
              title: const Text(
                '屏幕共享默认同步游戏/系统音频',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
              ),
              subtitle: const Text(
                '关闭后仅推流视频画面；观众端可随时独立开启或静音',
                style: TextStyle(fontSize: 12, color: AstraColors.stardustSecondary),
              ),
              value: _captureAudio,
              onChanged: (v) => setState(() => _captureAudio = v),
            ),

            const Divider(height: 20),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                widget.controller.notificationPermissionStatus == 'granted'
                    ? Icons.notifications_active_rounded
                    : Icons.notifications_off_rounded,
                color: widget.controller.notificationPermissionStatus == 'granted'
                    ? AstraColors.emeraldSignal
                    : AstraColors.supernovaGold,
              ),
              title: const Text(
                '系统级赛场消息推送通知',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
              ),
              subtitle: Text(
                widget.controller.notificationPermissionStatus == 'granted'
                    ? '已开启系统通知（切至游戏后台也可看到结算排名与下一局提醒）'
                    : (widget.controller.notificationPermissionStatus == 'channel_muted'
                        ? '渠道横幅提醒被关闭，请前往系统设置开启「悬浮/横幅通知」'
                        : '尚未授权系统消息通知，玩家切入游戏后将收不到阶段提醒'),
                style: const TextStyle(fontSize: 12, color: AstraColors.stardustSecondary),
              ),
              trailing: TextButton(
                onPressed: () async {
                  if (widget.controller.notificationPermissionStatus == 'denied' ||
                      widget.controller.notificationPermissionStatus == 'channel_muted') {
                    await widget.controller.openSystemNotificationSettings();
                  } else {
                    await widget.controller.requestSystemNotificationPermission();
                  }
                  if (mounted) setState(() {});
                },
                child: Text(
                  widget.controller.notificationPermissionStatus == 'granted'
                      ? '系统设置'
                      : '立即开启',
                ),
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
                  label: '保存配置',
                  icon: Icons.check_rounded,
                  onPressed: _save,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> showAstraSettings(BuildContext context, AstraCastController controller) async {
  await showDialog<void>(
    context: context,
    barrierColor: const Color(0xAA02040D),
    builder: (_) => Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 540),
        child: AstraSettingsSheet(controller: controller),
      ),
    ),
  );
}
