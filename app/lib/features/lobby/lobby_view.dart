import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../core/models/astra_models.dart';
import '../../core/rtc/astracast_controller.dart';
import '../../theme/astra_theme.dart';
import '../../theme/astra_widgets.dart';
import '../settings/settings_view.dart';

class LobbyView extends StatefulWidget {
  const LobbyView({super.key, required this.controller});

  final AstraCastController controller;

  @override
  State<LobbyView> createState() => _LobbyViewState();
}

class _LobbyViewState extends State<LobbyView> {
  final _roomNameCtrl = TextEditingController(text: '猎户座星穹厅');
  final _hostPassCtrl = TextEditingController();
  final _relayAddrCtrl = TextEditingController();

  final _joinAddrCtrl = TextEditingController();
  final _joinCodeCtrl = TextEditingController();
  final _joinPassCtrl = TextEditingController();

  late bool _useLocalHostMode;
  bool _enableAstroDxDuel = false;

  @override
  void initState() {
    super.initState();
    _useLocalHostMode = Platform.isWindows;
    _relayAddrCtrl.text = widget.controller.savedRelayAddress;
    if (widget.controller.savedRelayAddress.isNotEmpty) {
      _joinAddrCtrl.text = widget.controller.savedRelayAddress;
    }
  }

  @override
  void dispose() {
    _roomNameCtrl.dispose();
    _hostPassCtrl.dispose();
    _relayAddrCtrl.dispose();
    _joinAddrCtrl.dispose();
    _joinCodeCtrl.dispose();
    _joinPassCtrl.dispose();
    super.dispose();
  }

  void _onJoinAddressChanged(String value) {
    final parsed = ParsedInviteLink.tryParse(value);
    if (parsed != null) {
      _joinAddrCtrl.text = parsed.serverAddress;
      _joinCodeCtrl.text = parsed.roomCode;
      _joinAddrCtrl.selection = TextSelection.collapsed(offset: _joinAddrCtrl.text.length);
      setState(() {});
    }
  }

  Future<void> _handleCreateRoom() async {
    if (_useLocalHostMode && Platform.isWindows) {
      await widget.controller.createLocalHostRoom(
        roomName: _roomNameCtrl.text,
        password: _hostPassCtrl.text,
        astrodxDuel: _enableAstroDxDuel,
      );
    } else {
      final addr = _relayAddrCtrl.text.trim();
      if (addr.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('请填写中继服务器地址，例如 relay.example.com:7788')),
        );
        return;
      }
      await widget.controller.createRelayRoom(
        serverAddress: addr,
        roomName: _roomNameCtrl.text,
        password: _hostPassCtrl.text,
        astrodxDuel: _enableAstroDxDuel,
      );
    }
  }

  Future<void> _handleJoinRoom() async {
    var addr = _joinAddrCtrl.text.trim();
    var code = _joinCodeCtrl.text.trim().toUpperCase();

    final parsed = ParsedInviteLink.tryParse(addr);
    if (parsed != null) {
      addr = parsed.serverAddress;
      code = parsed.roomCode;
    }

    if (addr.isEmpty || code.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请输入主机/服务器地址与 6 位星域邀请码，或直接粘贴 astra:// 链接')),
      );
      return;
    }

    await widget.controller.joinRoom(
      serverAddress: addr,
      roomCode: code,
      password: _joinPassCtrl.text,
    );
  }

  Future<void> _joinBeacon(DiscoveryBeacon beacon) async {
    if (!beacon.hasPassword) {
      await widget.controller.joinRoom(
        serverAddress: beacon.serverAddress,
        roomCode: beacon.roomCode,
      );
      return;
    }
    final passCtrl = TextEditingController();
    final pass = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AstraColors.nebulaSurface,
        title: Text('加入 ${beacon.roomName}'),
        content: TextField(
          controller: passCtrl,
          obscureText: true,
          decoration: const InputDecoration(labelText: '请输入星域访问密钥'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          AstraGradientButton(
            label: '加入',
            compact: true,
            onPressed: () => Navigator.pop(ctx, passCtrl.text),
          ),
        ],
      ),
    );
    passCtrl.dispose();
    if (pass != null) {
      await widget.controller.joinRoom(
        serverAddress: beacon.serverAddress,
        roomCode: beacon.roomCode,
        password: pass,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final busy = c.connectionState == AstraConnectionState.connecting;
    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 880;

    return SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1160),
          child: SingleChildScrollView(
            padding: EdgeInsets.symmetric(
              horizontal: isWide ? 32 : 16,
              vertical: isWide ? 24 : 16,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Top Header Bar
                _buildHeader(context, c, isWide),
                const SizedBox(height: 24),

                // Error or Connecting Notice Banner
                if (c.lastError != null) ...[
                  _StatusBanner(
                    icon: Icons.error_outline_rounded,
                    color: AstraColors.redshiftAlert,
                    message: c.lastError!,
                    onDismiss: c.clearError,
                  ),
                  const SizedBox(height: 16),
                ] else if (c.statusNotice != null) ...[
                  _StatusBanner(
                    icon: Icons.rocket_launch_rounded,
                    color: AstraColors.starlightCyan,
                    message: c.statusNotice!,
                    loading: true,
                  ),
                  const SizedBox(height: 16),
                ],

                // Primary Two-Card Grid: Host Star-Domain + Join Star-Domain
                if (isWide)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: _buildHostCard(busy)),
                      const SizedBox(width: 20),
                      Expanded(child: _buildJoinCard(busy)),
                    ],
                  )
                else ...[
                  _buildHostCard(busy),
                  const SizedBox(height: 16),
                  _buildJoinCard(busy),
                ],

                const SizedBox(height: 22),

                // LAN Starfield Radar
                _buildLanRadarSection(c, busy),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context, AstraCastController c, bool isWide) {
    return Row(
      children: [
        AstraLogoMark(size: isWide ? 48 : 40),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 10,
                runSpacing: 4,
                children: [
                  ShaderMask(
                    shaderCallback: (rect) => AstraColors.starlightGradient.createShader(rect),
                    child: Text(
                      'AstraCast',
                      style: TextStyle(
                        fontSize: isWide ? 28 : 22,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.8,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                    decoration: BoxDecoration(
                      color: AstraColors.starlightCyan.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: AstraColors.starlightCyan.withValues(alpha: 0.45),
                      ),
                    ),
                    child: const Text(
                      '1080p · 60fps',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: AstraColors.starlightCyan,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              const Text(
                '星穹映界 · 跨平台硬件加速超清屏幕共享',
                style: TextStyle(
                  fontSize: 12.5,
                  color: AstraColors.stardustSecondary,
                ),
              ),
            ],
          ),
        ),
        if (isWide) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              color: const Color(0x88101836),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: AstraColors.borderSubtle),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  platformIcon(c.currentPlatformTag),
                  size: 15,
                  color: AstraColors.starlightCyan,
                ),
                const SizedBox(width: 7),
                Text(
                  c.displayName,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AstraColors.stardustPrimary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
        ],
        IconButton.filledTonal(
          onPressed: () => showAstraSettings(context, c),
          tooltip: '星穹实验室设置',
          style: IconButton.styleFrom(
            backgroundColor: const Color(0x99121B3B),
            foregroundColor: AstraColors.stardustPrimary,
            side: const BorderSide(color: AstraColors.borderGlow),
          ),
          icon: const Icon(Icons.tune_rounded),
        ),
      ],
    );
  }

  Widget _buildHostCard(bool busy) {
    final isWin = Platform.isWindows;
    return NebulaGlassCard(
      highlight: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AstraColors.pulsarViolet.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: AstraColors.pulsarViolet.withValues(alpha: 0.5),
                  ),
                ),
                child: const Icon(
                  Icons.hub_rounded,
                  color: AstraColors.starlightCyan,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '开启星域主机',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: AstraColors.stardustPrimary,
                      ),
                    ),
                    Text(
                      '单流上行 · SFU 多端零转码分发，满帧不掉速',
                      style: TextStyle(
                        fontSize: 12,
                        color: AstraColors.stardustSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // Hybrid mode selector
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: const Color(0x88080D20),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AstraColors.borderSubtle),
            ),
            child: Row(
              children: [
                if (isWin)
                  Expanded(
                    child: _ModeTab(
                      label: '本地直连主机 (内嵌 SFU)',
                      selected: _useLocalHostMode,
                      onTap: () => setState(() => _useLocalHostMode = true),
                    ),
                  ),
                Expanded(
                  child: _ModeTab(
                    label: isWin ? '云端中继服务器' : '连接中继服务器开房',
                    selected: !_useLocalHostMode || !isWin,
                    onTap: () => setState(() => _useLocalHostMode = false),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),

          if (!_useLocalHostMode || !isWin) ...[
            TextField(
              controller: _relayAddrCtrl,
              decoration: const InputDecoration(
                labelText: '中继服务器地址',
                hintText: '例如：192.168.1.10:7788 或 relay.domain.com:7788',
                prefixIcon: Icon(Icons.dns_rounded, color: AstraColors.pulsarViolet),
              ),
            ),
            const SizedBox(height: 12),
          ],

          TextField(
            controller: _roomNameCtrl,
            decoration: const InputDecoration(
              labelText: '星域房间名称',
              hintText: '如：猎户座星穹厅',
              prefixIcon: Icon(Icons.auto_awesome_rounded, color: AstraColors.supernovaGold),
            ),
          ),
          const SizedBox(height: 12),

          TextField(
            controller: _hostPassCtrl,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: '访问密钥（可选，留空公开加入）',
              prefixIcon: Icon(Icons.lock_outline_rounded, color: AstraColors.stardustMuted),
            ),
          ),
          const SizedBox(height: 12),

          // AstroDX Duel Mode Checkbox Card
          InkWell(
            onTap: () => setState(() => _enableAstroDxDuel = !_enableAstroDxDuel),
            borderRadius: BorderRadius.circular(14),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: _enableAstroDxDuel
                    ? AstraColors.pulsarViolet.withValues(alpha: 0.22)
                    : const Color(0x66080D20),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: _enableAstroDxDuel
                      ? AstraColors.starlightCyan.withValues(alpha: 0.78)
                      : AstraColors.borderSubtle,
                ),
              ),
              child: Row(
                children: [
                  Checkbox(
                    value: _enableAstroDxDuel,
                    onChanged: (v) => setState(() => _enableAstroDxDuel = v ?? false),
                    activeColor: AstraColors.starlightCyan,
                    checkColor: AstraColors.abyssVoid,
                    visualDensity: VisualDensity.compact,
                  ),
                  const SizedBox(width: 6),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.sports_esports_rounded, size: 16, color: AstraColors.starlightCyan),
                            SizedBox(width: 6),
                            Text(
                              'AstroDX 对决房间',
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w800,
                                color: AstraColors.stardustPrimary,
                              ),
                            ),
                          ],
                        ),
                        SizedBox(height: 2),
                        Text(
                          '开启个人 1v1 / 多人观战舞台 · 自动识曲/结算排名 · 音画同步',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: AstraColors.stardustSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),

          SizedBox(
            width: double.infinity,
            child: AstraGradientButton(
              label: (_useLocalHostMode && isWin) ? '一键点燃本地星域主机' : '在云端中继创建星域',
              icon: Icons.rocket_launch_rounded,
              isLoading: busy,
              onPressed: busy ? null : _handleCreateRoom,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildJoinCard(bool busy) {
    return NebulaGlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AstraColors.starlightCyan.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: AstraColors.starlightCyan.withValues(alpha: 0.45),
                  ),
                ),
                child: const Icon(
                  Icons.travel_explore_rounded,
                  color: AstraColors.starlightCyan,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '接入星域',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: AstraColors.stardustPrimary,
                      ),
                    ),
                    Text(
                      '输入主机地址 + 6 位星域码，或直接粘贴 astra:// 链接',
                      style: TextStyle(
                        fontSize: 12,
                        color: AstraColors.stardustSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          TextField(
            controller: _joinAddrCtrl,
            onChanged: _onJoinAddressChanged,
            decoration: const InputDecoration(
              labelText: '主机 IP / 域名 或 astra:// 快捷链接',
              hintText: '192.168.1.8:7788 或 astra://192.168.1.8:7788/A7K2P9',
              prefixIcon: Icon(Icons.link_rounded, color: AstraColors.starlightCyan),
            ),
          ),
          const SizedBox(height: 12),

          TextField(
            controller: _joinCodeCtrl,
            textCapitalization: TextCapitalization.characters,
            decoration: const InputDecoration(
              labelText: '6 位星域邀请码',
              hintText: '例如：A7K2P9',
              prefixIcon: Icon(Icons.tag_rounded, color: AstraColors.pulsarViolet),
            ),
          ),
          const SizedBox(height: 12),

          TextField(
            controller: _joinPassCtrl,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: '访问密钥（如房主设置了密码）',
              prefixIcon: Icon(Icons.key_rounded, color: AstraColors.stardustMuted),
            ),
          ),
          const SizedBox(height: 18),

          SizedBox(
            width: double.infinity,
            child: AstraGradientButton(
              label: '跃迁加入星域',
              icon: Icons.login_rounded,
              isLoading: busy,
              onPressed: busy ? null : _handleJoinRoom,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLanRadarSection(AstraCastController c, bool busy) {
    final rooms = c.discoveredRooms;
    return NebulaGlassCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: [
              const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.radar_rounded, color: AstraColors.starlightCyan, size: 20),
                  SizedBox(width: 8),
                  Text(
                    '局域网星域雷达',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: AstraColors.stardustPrimary,
                    ),
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: AstraColors.emeraldSignal.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  rooms.isEmpty ? '扫描中 · UDP :47777' : '发现 ${rooms.length} 个附近星域',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: AstraColors.emeraldSignal,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (rooms.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 14),
              child: Row(
                children: [
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: AstraColors.stardustMuted,
                    ),
                  ),
                  SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      '正在自动搜索同一局域网内已开启的 AstraCast 主机，发现后可直接一键加入...',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: AstraColors.stardustMuted,
                      ),
                    ),
                  ),
                ],
              ),
            )
          else
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: rooms.map((b) {
                return SizedBox(
                  width: 320,
                  child: InkWell(
                    onTap: busy ? null : () => _joinBeacon(b),
                    borderRadius: BorderRadius.circular(16),
                    child: Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: const Color(0x77090F24),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: b.streamingCount > 0
                              ? AstraColors.starlightCyan.withValues(alpha: 0.55)
                              : AstraColors.borderSubtle,
                        ),
                      ),
                      child: Row(
                        children: [
                          OrbitalPulseAvatar(
                            platform: 'windows',
                            isHost: true,
                            isLive: b.streamingCount > 0,
                            size: 42,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        b.roomName,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                    if (b.hasPassword)
                                      const Icon(
                                        Icons.lock_rounded,
                                        size: 13,
                                        color: AstraColors.supernovaGold,
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  '房主 ${b.hostName} · ${b.memberCount} 人在线 · ${b.serverAddress}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    color: AstraColors.stardustSecondary,
                                  ),
                                ),
                                const SizedBox(height: 5),
                                Row(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: AstraColors.pulsarViolet.withValues(alpha: 0.22),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        b.roomCode,
                                        style: AstraTheme.telemetryStyle.copyWith(
                                          fontSize: 11,
                                          color: AstraColors.starlightCyan,
                                        ),
                                      ),
                                    ),
                                    if (b.astrodxDuel) ...[
                                      const SizedBox(width: 6),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: AstraColors.starlightCyan.withValues(alpha: 0.18),
                                          borderRadius: BorderRadius.circular(6),
                                          border: Border.all(color: AstraColors.starlightCyan.withValues(alpha: 0.5)),
                                        ),
                                        child: const Text(
                                          'AstroDX 对决',
                                          style: TextStyle(
                                            fontSize: 10,
                                            fontWeight: FontWeight.w800,
                                            color: AstraColors.starlightCyan,
                                          ),
                                        ),
                                      ),
                                    ],
                                    if (b.streamingCount > 0) ...[
                                      const SizedBox(width: 6),
                                      Text(
                                        '● ${b.streamingCount} 路投映中',
                                        style: const TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                          color: AstraColors.starlightCyan,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
        ],
      ),
    );
  }
}

class _ModeTab extends StatelessWidget {
  const _ModeTab({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(9),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 10),
        decoration: BoxDecoration(
          color: selected ? AstraColors.pulsarViolet.withValues(alpha: 0.30) : Colors.transparent,
          borderRadius: BorderRadius.circular(9),
          border: selected
              ? Border.all(color: AstraColors.pulsarViolet.withValues(alpha: 0.65))
              : null,
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? AstraColors.stardustPrimary : AstraColors.stardustMuted,
          ),
        ),
      ),
    );
  }
}

class _StatusBanner extends StatelessWidget {
  const _StatusBanner({
    required this.icon,
    required this.color,
    required this.message,
    this.loading = false,
    this.onDismiss,
  });

  final IconData icon;
  final Color color;
  final String message;
  final bool loading;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Row(
        children: [
          if (loading)
            SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2, color: color),
            )
          else
            Icon(icon, color: color, size: 19),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              message,
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: color),
            ),
          ),
          if (onDismiss != null)
            IconButton(
              onPressed: onDismiss,
              icon: Icon(Icons.close_rounded, size: 17, color: color),
              visualDensity: VisualDensity.compact,
            ),
        ],
      ),
    );
  }
}
