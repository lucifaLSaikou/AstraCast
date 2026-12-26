import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/models/astra_models.dart';
import '../../core/rtc/astracast_controller.dart';
import '../../theme/astra_theme.dart';
import '../../theme/astra_widgets.dart';
import '../broadcast/source_picker_sheet.dart';
import '../settings/settings_view.dart';
import '../viewer/stream_viewer_stage.dart';
import 'duel_spectator_stage.dart';
import 'room_chat_panel.dart';

class RoomWorkspaceView extends StatefulWidget {
  const RoomWorkspaceView({super.key, required this.controller});

  final AstraCastController controller;

  @override
  State<RoomWorkspaceView> createState() => _RoomWorkspaceViewState();
}

class _RoomWorkspaceViewState extends State<RoomWorkspaceView> {
  AstraCastController get controller => widget.controller;
  int _sidebarTab = 0; // 0 = 成员列表, 1 = 星域聊天室
  String _promptedNotifRoomCode = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybePromptNotificationPermission());
  }

  Future<void> _maybePromptNotificationPermission() async {
    if (!mounted) return;
    final room = controller.currentRoom;
    if (room == null || !room.astrodxDuel) return;
    if (_promptedNotifRoomCode == room.roomCode) return;
    await controller.refreshNotificationPermission();
    if (!mounted) return;
    final status = controller.notificationPermissionStatus;
    if (status == 'granted') return;
    _promptedNotifRoomCode = room.roomCode;

    final needsSettings = status == 'denied' || status == 'channel_muted';
    await showDialog<void>(
      context: context,
      barrierColor: const Color(0xAA02040D),
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: NebulaGlassCard(
            highlight: true,
            backgroundColor: const Color(0xEC0C132D),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.notifications_active_rounded, color: AstraColors.supernovaGold, size: 24),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        '开启系统消息推送通知',
                        style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: Colors.white),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  status == 'channel_muted'
                      ? '检测到「AstroDX 对决阶段提醒」渠道的横幅/声音已被系统关闭。切入游戏后软件内提示不可见，请前往系统设置开启悬浮横幅通知，以便实时收到排名结算和开曲提醒！'
                      : '游玩 AstroDX 时软件位于后台，无法看到软件内提示。请授权 AstraCast 发送系统级通知横幅（结算排名、返回选曲与下一局就绪提醒），我们不会在对局进行中打扰你。',
                  style: const TextStyle(fontSize: 13, color: AstraColors.stardustSecondary, height: 1.5),
                ),
                const SizedBox(height: 18),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      child: const Text('稍后再说'),
                    ),
                    const SizedBox(width: 10),
                    AstraGradientButton(
                      label: needsSettings ? '去系统设置开启' : '立即授权通知',
                      icon: needsSettings ? Icons.settings_rounded : Icons.check_circle_outline_rounded,
                      compact: true,
                      onPressed: () async {
                        Navigator.of(ctx).pop();
                        if (needsSettings) {
                          await controller.openSystemNotificationSettings();
                        } else {
                          await controller.requestSystemNotificationPermission();
                        }
                      },
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _openMobileChatSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final bottomInset = MediaQuery.viewInsetsOf(ctx).bottom;
        return Padding(
          padding: EdgeInsets.only(bottom: bottomInset),
          child: Container(
            height: MediaQuery.sizeOf(ctx).height * 0.72,
            decoration: const BoxDecoration(
              color: Color(0xF20A1024),
              borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
              border: Border(
                top: BorderSide(color: AstraColors.starlightCyan, width: 1.2),
              ),
            ),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(
              children: [
                Container(
                  width: 42,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 10),
                  decoration: BoxDecoration(
                    color: AstraColors.borderSubtle,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
                Row(
                  children: [
                    const Icon(Icons.forum_rounded, size: 18, color: AstraColors.starlightCyan),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        '星域聊天室 & 赛场指令 (!ban / !pool)',
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w800,
                          color: AstraColors.stardustPrimary,
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      icon: const Icon(Icons.close_rounded, color: AstraColors.stardustSecondary),
                      visualDensity: VisualDensity.compact,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: RoomChatPanel(controller: controller, isSheet: true),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _copyText(BuildContext context, String text, String label) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已复制$label：$text')),
    );
  }

  Future<void> _showInviteDialog(BuildContext context) async {
    final room = controller.currentRoom;
    if (room == null) return;
    final inviteUri = controller.shareableInviteUri;
    final serverHost = controller.shareableServerHost;

    await showDialog<void>(
      context: context,
      barrierColor: const Color(0xAA02040D),
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: NebulaGlassCard(
            highlight: true,
            backgroundColor: const Color(0xEC0C132D),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  '星域通行证',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: AstraColors.stardustPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  room.roomName,
                  style: const TextStyle(fontSize: 13, color: AstraColors.stardustSecondary),
                ),
                const SizedBox(height: 16),
                if (inviteUri.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(18),
                    ),
                    child: QrImageView(
                      data: inviteUri,
                      version: QrVersions.auto,
                      size: 170,
                      eyeStyle: const QrEyeStyle(
                        eyeShape: QrEyeShape.circle,
                        color: AstraColors.abyssVoid,
                      ),
                      dataModuleStyle: const QrDataModuleStyle(
                        dataModuleShape: QrDataModuleShape.circle,
                        color: AstraColors.deepCosmos,
                      ),
                    ),
                  ),
                const SizedBox(height: 16),
                Text(room.roomCode, style: AstraTheme.codeDisplayStyle),
                const SizedBox(height: 6),
                Text(
                  '主机地址：$serverHost',
                  style: AstraTheme.telemetryStyle.copyWith(
                    color: AstraColors.stardustSecondary,
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => _copyText(context, room.roomCode, '星域码'),
                        icon: const Icon(Icons.copy_rounded, size: 16),
                        label: const Text('复制星域码'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: AstraGradientButton(
                        label: '复制快捷链接',
                        icon: Icons.link_rounded,
                        compact: true,
                        onPressed: () => _copyText(
                          context,
                          inviteUri.isNotEmpty ? inviteUri : '$serverHost / ${room.roomCode}',
                          '星域链接',
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final room = controller.currentRoom;
    if (room == null) return const SizedBox.shrink();

    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 920;

    // On mobile / compact screens, Duel Spectator Mode or single stream goes full-bleed stage.
    if (!isWide && controller.isDuelSpectating) {
      return Scaffold(
        backgroundColor: const Color(0xFF040611),
        body: SafeArea(
          child: DuelSpectatorStage(
            controller: controller,
            isFullScreenRoute: true,
          ),
        ),
      );
    }
    if (!isWide && controller.watchingStream != null) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: StreamViewerStage(
            controller: controller,
            stream: controller.watchingStream!,
            isFullScreenRoute: true,
          ),
        ),
      );
    }

    if (isWide) {
      return _buildDesktopStarshipLayout(context, room);
    }
    return _buildMobileOrbitLayout(context, room);
  }

  // ===========================================================================
  // Windows / Wide Desktop Starship Command Layout (Discord-inspired 3-zone)
  // ===========================================================================
  Widget _buildDesktopStarshipLayout(BuildContext context, RoomSnapshot room) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            // 1. Left Slim Cosmic Rail
            NebulaGlassCard(
              padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 10),
              borderRadius: 20,
              child: Column(
                children: [
                  const AstraLogoMark(size: 38),
                  const SizedBox(height: 18),
                  _RailButton(
                    icon: Icons.public_rounded,
                    tooltip: '星轨总览',
                    active: controller.watchingStream == null && !controller.isDuelSpectating,
                    onTap: () {
                      controller.stopWatching();
                      controller.exitDuelSpectatorMode();
                    },
                  ),
                  if (room.astrodxDuel) ...[
                    const SizedBox(height: 10),
                    _RailButton(
                      icon: Icons.sports_esports_rounded,
                      tooltip: controller.isDuelSpectating ? '退出 AstroDX 观战模式' : '进入 AstroDX 观战模式',
                      active: controller.isDuelSpectating,
                      highlightColor: AstraColors.supernovaGold,
                      onTap: () {
                        if (controller.isDuelSpectating) {
                          controller.exitDuelSpectatorMode();
                        } else {
                          controller.enterDuelSpectatorMode();
                        }
                      },
                    ),
                  ],
                  const SizedBox(height: 10),
                  _RailButton(
                    icon: controller.isPublishing
                        ? Icons.stop_screen_share_rounded
                        : Icons.screen_share_rounded,
                    tooltip: controller.isPublishing ? '停止我的投映' : '发起 1080p60 投映',
                    active: controller.isPublishing,
                    highlightColor: controller.isPublishing
                        ? AstraColors.redshiftAlert
                        : AstraColors.starlightCyan,
                    onTap: () {
                      if (controller.isPublishing) {
                        controller.stopScreenShare();
                      } else {
                        showAstraBroadcastPicker(context, controller);
                      }
                    },
                  ),
                  const SizedBox(height: 10),
                  _RailButton(
                    icon: Icons.qr_code_2_rounded,
                    tooltip: '星域邀请码与二维码',
                    onTap: () => _showInviteDialog(context),
                  ),
                  const SizedBox(height: 10),
                  _RailButton(
                    icon: Icons.forum_rounded,
                    tooltip: '星域聊天与赛场指令 (!ban / !pool)',
                    active: _sidebarTab == 1,
                    badgeCount: _sidebarTab == 1 ? 0 : controller.unreadChatCount,
                    highlightColor: AstraColors.pulsarViolet,
                    onTap: () => setState(() => _sidebarTab = _sidebarTab == 1 ? 0 : 1),
                  ),
                  const Spacer(),
                  _RailButton(
                    icon: Icons.tune_rounded,
                    tooltip: '星穹实验室设置',
                    onTap: () => showAstraSettings(context, controller),
                  ),
                  const SizedBox(height: 10),
                  _RailButton(
                    icon: Icons.logout_rounded,
                    tooltip: '离开星域',
                    highlightColor: AstraColors.redshiftAlert,
                    onTap: () => controller.leaveRoom(),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 14),

            // 2. Center Main Stage (1080p60 Cinema OR Orbital Constellation Hub)
            Expanded(
              child: Column(
                children: [
                  _buildTopCommandBar(context, room),
                  const SizedBox(height: 12),
                  if (controller.lastError != null) ...[
                    _buildRoomAlertBanner(
                      color: AstraColors.redshiftAlert,
                      message: controller.lastError!,
                      onDismiss: controller.clearError,
                    ),
                    const SizedBox(height: 10),
                  ] else if (controller.statusNotice != null) ...[
                    _buildRoomAlertBanner(
                      color: AstraColors.starlightCyan,
                      message: controller.statusNotice!,
                      loading: true,
                    ),
                    const SizedBox(height: 10),
                  ],
                  if (room.astrodxDuel &&
                      controller.notificationPermissionStatus != 'granted' &&
                      controller.notificationPermissionStatus != 'unknown') ...[
                    _buildNotifPermissionBar(context),
                    const SizedBox(height: 10),
                  ],
                  if (controller.isPublishing) ...[
                    _buildPublishingStatusStrip(context),
                    const SizedBox(height: 12),
                  ],
                  Expanded(
                    child: controller.isDuelSpectating
                        ? DuelSpectatorStage(controller: controller)
                        : (controller.watchingStream != null
                            ? StreamViewerStage(
                                controller: controller,
                                stream: controller.watchingStream!,
                              )
                            : _buildStarfieldRoomStage(context, room)),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 14),

            // 3. Right Member & Live Chat Orbit Drawer
            SizedBox(
              width: 312,
              child: NebulaGlassCard(
                padding: const EdgeInsets.all(14),
                borderRadius: 20,
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: _SidebarTabButton(
                            label: '成员 (${room.members.length})',
                            icon: Icons.groups_rounded,
                            selected: _sidebarTab == 0,
                            onTap: () => setState(() => _sidebarTab = 0),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _SidebarTabButton(
                            label: '聊天指令',
                            icon: Icons.forum_rounded,
                            selected: _sidebarTab == 1,
                            badgeCount: _sidebarTab == 1 ? 0 : controller.unreadChatCount,
                            onTap: () => setState(() => _sidebarTab = 1),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Expanded(
                      child: _sidebarTab == 1
                          ? RoomChatPanel(controller: controller)
                          : _buildOrbitSidebarContent(context, room),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopCommandBar(BuildContext context, RoomSnapshot room) {
    return NebulaGlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      borderRadius: 18,
      child: Row(
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: const BoxDecoration(
              color: AstraColors.emeraldSignal,
              shape: BoxShape.circle,
              boxShadow: [BoxShadow(color: AstraColors.emeraldSignal, blurRadius: 10)],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    room.roomName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: AstraColors.stardustPrimary,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                InkWell(
                  onTap: () => _copyText(context, room.roomCode, '星域码'),
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: AstraColors.starlightCyan.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: AstraColors.starlightCyan.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '# ${room.roomCode}',
                          style: AstraTheme.telemetryStyle.copyWith(
                            color: AstraColors.starlightCyan,
                            letterSpacing: 1.5,
                          ),
                        ),
                        const SizedBox(width: 6),
                        const Icon(Icons.copy_rounded, size: 13, color: AstraColors.starlightCyan),
                      ],
                    ),
                  ),
                ),
                if (room.astrodxDuel) ...[
                  const SizedBox(width: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: AstraColors.pulsarViolet.withValues(alpha: 0.25),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: AstraColors.pulsarViolet.withValues(alpha: 0.7)),
                    ),
                    child: const Text(
                      '🎮 AstroDX 对决房',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        color: AstraColors.stardustPrimary,
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 10),
                Text(
                  controller.isEmbeddedHostRunning ? '本地主机 SFU' : '中继 SFU',
                  style: const TextStyle(
                    fontSize: 12,
                    color: AstraColors.stardustSecondary,
                  ),
                ),
                if (controller.signalingRttMs > 0) ...[
                  const SizedBox(width: 8),
                  Text(
                    '· ${controller.signalingRttMs}ms',
                    style: AstraTheme.telemetryStyle.copyWith(
                      fontSize: 11.5,
                      color: AstraColors.emeraldSignal,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (room.astrodxDuel) ...[
            FilledButton.tonalIcon(
              onPressed: () {
                if (controller.isDuelSpectating) {
                  controller.exitDuelSpectatorMode();
                } else {
                  controller.enterDuelSpectatorMode();
                }
              },
              style: FilledButton.styleFrom(
                backgroundColor: controller.isDuelSpectating
                    ? AstraColors.supernovaGold.withValues(alpha: 0.28)
                    : AstraColors.pulsarViolet.withValues(alpha: 0.28),
                foregroundColor: controller.isDuelSpectating
                    ? AstraColors.supernovaGold
                    : AstraColors.starlightCyan,
                side: BorderSide(
                  color: controller.isDuelSpectating
                      ? AstraColors.supernovaGold
                      : AstraColors.starlightCyan.withValues(alpha: 0.65),
                ),
              ),
              icon: Icon(
                controller.isDuelSpectating
                    ? Icons.exit_to_app_rounded
                    : Icons.sports_esports_rounded,
                size: 16,
              ),
              label: Text(
                controller.isDuelSpectating ? '退出观战' : '观战模式',
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
            const SizedBox(width: 10),
          ],
          OutlinedButton.icon(
            onPressed: () => _showInviteDialog(context),
            icon: const Icon(Icons.qr_code_rounded, size: 16),
            label: const Text('邀请成员'),
          ),
          const SizedBox(width: 10),
          AstraGradientButton(
            label: controller.isPublishing ? '停止投映' : '开启屏幕投映',
            icon: controller.isPublishing
                ? Icons.stop_screen_share_rounded
                : Icons.screen_share_rounded,
            destructive: controller.isPublishing,
            compact: true,
            onPressed: () {
              if (controller.isPublishing) {
                controller.stopScreenShare();
              } else {
                showAstraBroadcastPicker(context, controller);
              }
            },
          ),
        ],
      ),
    );
  }

  Widget _buildNotifPermissionBar(BuildContext context) {
    final status = controller.notificationPermissionStatus;
    final needsSettings = status == 'denied' || status == 'channel_muted';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: AstraColors.supernovaGold.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AstraColors.supernovaGold.withValues(alpha: 0.55)),
      ),
      child: Row(
        children: [
          const Icon(Icons.notifications_off_rounded, color: AstraColors.supernovaGold, size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              status == 'channel_muted'
                  ? '系统横幅通知渠道被静音，请前往设置开启悬浮通知以在游戏后台接收结算提醒'
                  : '尚未开启系统消息通知权限，切入游戏后将无法看到结算与下一局提醒',
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AstraColors.supernovaGold),
            ),
          ),
          TextButton(
            onPressed: () {
              if (needsSettings) {
                controller.openSystemNotificationSettings();
              } else {
                controller.requestSystemNotificationPermission();
              }
            },
            child: Text(needsSettings ? '去设置开启' : '立即授权'),
          ),
        ],
      ),
    );
  }

  Widget _buildRoomAlertBanner({
    required Color color,
    required String message,
    bool loading = false,
    IconData icon = Icons.error_outline_rounded,
    VoidCallback? onDismiss,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.55)),
      ),
      child: Row(
        children: [
          if (loading)
            SizedBox(
              width: 15,
              height: 15,
              child: CircularProgressIndicator(strokeWidth: 2, color: color),
            )
          else
            Icon(icon, color: color, size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: color),
            ),
          ),
          if (onDismiss != null)
            IconButton(
              onPressed: onDismiss,
              icon: Icon(Icons.close_rounded, size: 16, color: color),
              visualDensity: VisualDensity.compact,
            ),
        ],
      ),
    );
  }

  Widget _buildPublishingStatusStrip(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            AstraColors.starlightCyan.withValues(alpha: 0.16),
            AstraColors.pulsarViolet.withValues(alpha: 0.16),
          ],
        ),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AstraColors.starlightCyan.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          const Icon(Icons.sensors_rounded, color: AstraColors.starlightCyan, size: 20),
          const SizedBox(width: 10),
          const Text(
            '正在星穹投映中',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w800,
              color: AstraColors.starlightCyan,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: TelemetryPill(telemetry: controller.publishTelemetry),
            ),
          ),
          const SizedBox(width: 10),
          TextButton.icon(
            onPressed: () => controller.stopScreenShare(),
            style: TextButton.styleFrom(foregroundColor: AstraColors.redshiftAlert),
            icon: const Icon(Icons.stop_circle_outlined, size: 17),
            label: const Text('结束'),
          ),
        ],
      ),
    );
  }

  Widget _buildStarfieldRoomStage(BuildContext context, RoomSnapshot room) {
    return NebulaGlassCard(
      padding: const EdgeInsets.all(20),
      borderRadius: 20,
      child: Column(
        children: [
          Expanded(
            child: OrbitalConstellationView(
              room: room,
              onWatchStream: (st) => controller.watchStream(st),
            ),
          ),
          const SizedBox(height: 12),
          if (room.streams.isNotEmpty) ...[
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '正在进行的星穹投映（${room.streams.length}）— 点击即刻进入 1080p60 观星影院',
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: AstraColors.starlightCyan,
                ),
              ),
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 92,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: room.streams.length,
                separatorBuilder: (_, _) => const SizedBox(width: 12),
                itemBuilder: (_, idx) => _LiveStreamCard(
                  stream: room.streams[idx],
                  isSelf: room.streams[idx].publisherId == controller.peerId,
                  onWatch: () => controller.watchStream(room.streams[idx]),
                ),
              ),
            ),
          ] else
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
              decoration: BoxDecoration(
                color: const Color(0x66080D20),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AstraColors.borderSubtle),
              ),
              child: Row(
                children: [
                  const Icon(Icons.auto_awesome_rounded, color: AstraColors.supernovaGold, size: 20),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Text(
                      '当前星域静谧等待中——你可以点击「开启屏幕投映」以 1080p60 广播画面，或邀请 Windows / iOS / Android 好友连入。',
                      style: TextStyle(fontSize: 12.5, color: AstraColors.stardustSecondary),
                    ),
                  ),
                  const SizedBox(width: 12),
                  AstraGradientButton(
                    label: '发起投映',
                    icon: Icons.screen_share_rounded,
                    compact: true,
                    onPressed: () => showAstraBroadcastPicker(context, controller),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildOrbitSidebarContent(BuildContext context, RoomSnapshot room) {
    final streamByPub = {for (final s in room.streams) s.publisherId: s};

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.groups_rounded, size: 18, color: AstraColors.starlightCyan),
            const SizedBox(width: 8),
            Text(
              '星轨成员（${room.members.length}）',
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                color: AstraColors.stardustPrimary,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Expanded(
          child: ListView.separated(
            itemCount: room.members.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (_, idx) {
              final m = room.members[idx];
              final st = streamByPub[m.peerId];
              final watching = st != null && controller.watchingStream?.streamId == st.streamId;

              return Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: watching
                      ? AstraColors.starlightCyan.withValues(alpha: 0.14)
                      : const Color(0x66090E22),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: watching
                        ? AstraColors.starlightCyan
                        : (st != null
                            ? AstraColors.pulsarViolet.withValues(alpha: 0.5)
                            : AstraColors.borderSubtle),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        OrbitalPulseAvatar(
                          platform: m.platform,
                          isHost: m.isHost,
                          isLive: st != null,
                          size: 36,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      m.displayName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                  if (m.peerId == controller.peerId)
                                    const Text(
                                      ' (我)',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: AstraColors.starlightCyan,
                                      ),
                                    ),
                                ],
                              ),
                              Text(
                                '${platformLabel(m.platform)}${m.isHost ? " · 房主" : ""}',
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: AstraColors.stardustMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (st != null)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: AstraColors.starlightCyan,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: const Text(
                              'LIVE',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w900,
                                color: AstraColors.abyssVoid,
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (st != null) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${st.width}x${st.height} @ ${st.fps}fps',
                              style: AstraTheme.telemetryStyle.copyWith(
                                fontSize: 11,
                                color: AstraColors.stardustSecondary,
                              ),
                            ),
                          ),
                          SizedBox(
                            height: 28,
                            child: FilledButton.tonal(
                              onPressed: watching
                                  ? () => controller.stopWatching()
                                  : () => controller.watchStream(st),
                              style: FilledButton.styleFrom(
                                padding: const EdgeInsets.symmetric(horizontal: 10),
                                backgroundColor: watching
                                    ? AstraColors.redshiftAlert.withValues(alpha: 0.25)
                                    : AstraColors.starlightCyan.withValues(alpha: 0.22),
                                foregroundColor: watching
                                    ? AstraColors.redshiftAlert
                                    : AstraColors.starlightCyan,
                              ),
                              child: Text(
                                watching ? '退出观看' : '观看投映',
                                style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
        ),
        const Divider(height: 20),
        Text(
          '主机接入：${controller.shareableServerHost}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AstraTheme.telemetryStyle.copyWith(
            fontSize: 11,
            color: AstraColors.stardustMuted,
          ),
        ),
      ],
    );
  }

  // ===========================================================================
  // Android & iOS Mobile Adaptive Layout
  // ===========================================================================
  Widget _buildMobileOrbitLayout(BuildContext context, RoomSnapshot room) {
    return SafeArea(
      child: Column(
        children: [
          // Compact Mobile Room Bar
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
            child: NebulaGlassCard(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              borderRadius: 16,
              child: Row(
                children: [
                  const AstraLogoMark(size: 32),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          room.roomName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                        ),
                        InkWell(
                          onTap: () => _copyText(context, room.roomCode, '星域码'),
                          child: Text(
                            '星域码 ${room.roomCode} · ${room.members.length} 人在线',
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: AstraColors.starlightCyan,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    onPressed: () => _showInviteDialog(context),
                    icon: const Icon(Icons.qr_code_2_rounded, color: AstraColors.starlightCyan),
                    tooltip: '邀请码',
                  ),
                  IconButton(
                    onPressed: () => showAstraSettings(context, controller),
                    icon: const Icon(Icons.tune_rounded, color: AstraColors.stardustSecondary),
                  ),
                  IconButton(
                    onPressed: () => controller.leaveRoom(),
                    icon: const Icon(Icons.logout_rounded, color: AstraColors.redshiftAlert),
                  ),
                ],
              ),
            ),
          ),

          if (controller.lastError != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              child: _buildRoomAlertBanner(
                color: AstraColors.redshiftAlert,
                message: controller.lastError!,
                onDismiss: controller.clearError,
              ),
            )
          else if (controller.statusNotice != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              child: _buildRoomAlertBanner(
                color: AstraColors.starlightCyan,
                message: controller.statusNotice!,
                loading: true,
              ),
            ),

          if (room.astrodxDuel &&
              controller.notificationPermissionStatus != 'granted' &&
              controller.notificationPermissionStatus != 'unknown')
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              child: _buildNotifPermissionBar(context),
            ),

          if (controller.isPublishing)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              child: _buildPublishingStatusStrip(context),
            ),

          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 96),
              children: [
                if (room.astrodxDuel) ...[
                  Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          AstraColors.pulsarViolet.withValues(alpha: 0.25),
                          AstraColors.starlightCyan.withValues(alpha: 0.16),
                        ],
                      ),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: AstraColors.starlightCyan.withValues(alpha: 0.65)),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.sports_esports_rounded, color: AstraColors.supernovaGold, size: 28),
                        const SizedBox(width: 12),
                        const Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'AstroDX 个人对决房',
                                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w900, color: Colors.white),
                              ),
                              Text(
                                '1v1 / 多人同步观战 · 自动识曲与结算排名',
                                style: TextStyle(fontSize: 11.5, color: AstraColors.stardustSecondary),
                              ),
                            ],
                          ),
                        ),
                        AstraGradientButton(
                          label: '观战模式',
                          icon: Icons.live_tv_rounded,
                          compact: true,
                          onPressed: () => controller.enterDuelSpectatorMode(),
                        ),
                      ],
                    ),
                  ),
                ],
                if (room.streams.isNotEmpty) ...[
                  const Text(
                    '正在进行的星穹投映（点击全屏观看）',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: AstraColors.starlightCyan,
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (final st in room.streams) ...[
                    _LiveStreamCard(
                      stream: st,
                      isSelf: st.publisherId == controller.peerId,
                      fullWidth: true,
                      onWatch: () => controller.watchStream(st),
                    ),
                    const SizedBox(height: 10),
                  ],
                ],
                NebulaGlassCard(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '星轨星图',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: AstraColors.stardustPrimary,
                        ),
                      ),
                      SizedBox(
                        height: 245,
                        child: OrbitalConstellationView(
                          room: room,
                          onWatchStream: (st) => controller.watchStream(st),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                NebulaGlassCard(
                  padding: const EdgeInsets.all(14),
                  child: SizedBox(
                    height: 260,
                    child: _buildOrbitSidebarContent(context, room),
                  ),
                ),
              ],
            ),
          ),

          // Mobile Floating Glass Action Dock
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: NebulaGlassCard(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              borderRadius: 999,
              highlight: true,
              child: Row(
                children: [
                  Expanded(
                    child: AstraGradientButton(
                      label: controller.isPublishing ? '停止我的屏幕投映' : '发起本机屏幕投映',
                      icon: controller.isPublishing
                          ? Icons.stop_screen_share_rounded
                          : Icons.screen_share_rounded,
                      destructive: controller.isPublishing,
                      compact: true,
                      onPressed: () {
                        if (controller.isPublishing) {
                          controller.stopScreenShare();
                        } else {
                          showAstraBroadcastPicker(context, controller);
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => _openMobileChatSheet(context),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AstraColors.starlightCyan,
                          side: BorderSide(
                            color: AstraColors.starlightCyan.withValues(alpha: 0.55),
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                        ),
                        icon: const Icon(Icons.forum_rounded, size: 17),
                        label: const Text(
                          '聊天/Ban',
                          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                        ),
                      ),
                      if (controller.unreadChatCount > 0)
                        Positioned(
                          right: -4,
                          top: -4,
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: const BoxDecoration(
                              color: AstraColors.redshiftAlert,
                              shape: BoxShape.circle,
                            ),
                            child: Text(
                              '${controller.unreadChatCount > 9 ? "9+" : controller.unreadChatCount}',
                              style: const TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w900,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SidebarTabButton extends StatelessWidget {
  const _SidebarTabButton({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
    this.badgeCount = 0,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;
  final int badgeCount;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? AstraColors.starlightCyan.withValues(alpha: 0.18)
              : const Color(0x55080D20),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? AstraColors.starlightCyan : AstraColors.borderSubtle,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 15,
              color: selected ? AstraColors.starlightCyan : AstraColors.stardustSecondary,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: selected ? AstraColors.starlightCyan : AstraColors.stardustSecondary,
                ),
              ),
            ),
            if (badgeCount > 0) ...[
              const SizedBox(width: 5),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: AstraColors.redshiftAlert,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  badgeCount > 9 ? '9+' : '$badgeCount',
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _RailButton extends StatelessWidget {
  const _RailButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
    this.highlightColor,
    this.badgeCount = 0,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool active;
  final Color? highlightColor;
  final int badgeCount;

  @override
  Widget build(BuildContext context) {
    final c = highlightColor ?? AstraColors.starlightCyan;
    return Tooltip(
      message: tooltip,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(14),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: active ? c.withValues(alpha: 0.22) : const Color(0x55080D20),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: active ? c : AstraColors.borderSubtle,
                ),
              ),
              child: Icon(
                icon,
                size: 21,
                color: active ? c : AstraColors.stardustSecondary,
              ),
            ),
          ),
          if (badgeCount > 0)
            Positioned(
              right: -3,
              top: -3,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: AstraColors.redshiftAlert,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  badgeCount > 9 ? '9+' : '$badgeCount',
                  style: const TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w900,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _LiveStreamCard extends StatelessWidget {
  const _LiveStreamCard({
    required this.stream,
    required this.isSelf,
    required this.onWatch,
    this.fullWidth = false,
  });

  final StreamInfo stream;
  final bool isSelf;
  final VoidCallback onWatch;
  final bool fullWidth;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: fullWidth ? double.infinity : 310,
      child: InkWell(
        onTap: onWatch,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [
                AstraColors.starlightCyan.withValues(alpha: 0.14),
                AstraColors.pulsarViolet.withValues(alpha: 0.16),
              ],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AstraColors.starlightCyan.withValues(alpha: 0.55)),
          ),
          child: Row(
            children: [
              OrbitalPulseAvatar(
                platform: stream.publisherPlatform,
                isLive: true,
                size: 44,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      stream.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: AstraColors.stardustPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${stream.publisherName}${isSelf ? " (本机预览)" : ""} · ${stream.width}x${stream.height} @ ${stream.fps}fps',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AstraTheme.telemetryStyle.copyWith(
                        fontSize: 11.5,
                        color: AstraColors.starlightCyan,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${stream.codec}${stream.hasAudio ? " · 🔊 有声" : ""} · ${stream.viewerCount} 人观看 · 点击进入影院',
                      style: const TextStyle(
                        fontSize: 11,
                        color: AstraColors.stardustSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.play_circle_fill_rounded, color: AstraColors.starlightCyan, size: 30),
            ],
          ),
        ),
      ),
    );
  }
}
