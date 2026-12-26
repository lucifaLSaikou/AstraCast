import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/astra_models.dart';
import '../../core/rtc/astracast_controller.dart';
import '../../theme/astra_theme.dart';
import '../../theme/astra_widgets.dart';

const List<Color> _duelAccents = [
  Color(0xFF38BDF8), // Cyan
  Color(0xFFFF5A6E), // Rose
  Color(0xFFF59E0B), // Gold
  Color(0xFFC084FC), // Violet
  Color(0xFF34D399), // Emerald
  Color(0xFFFB7185), // Coral
  Color(0xFF60A5FA), // Sky
  Color(0xFFFACC15), // Amber
];

/// Native AstroDX Duel Spectator Stage ([观战模式]):
/// - Full-auto flow: Song Intro detection -> Audio/Visual Auto-Sync -> 14Hz Live Scoring ->
///   5s Auto Final Ranking Showcase -> Auto Return
/// - Minimal top bar (OBS Source Copy + Collapsible Debug Menu + Exit); manual controls stay hidden
///   unless opened for troubleshooting.
class DuelSpectatorStage extends StatefulWidget {
  const DuelSpectatorStage({
    super.key,
    required this.controller,
    this.isFullScreenRoute = false,
  });

  final AstraCastController controller;
  final bool isFullScreenRoute;

  @override
  State<DuelSpectatorStage> createState() => _DuelSpectatorStageState();
}

class _DuelSpectatorStageState extends State<DuelSpectatorStage> {
  AstraCastController get controller => widget.controller;
  bool _showDebugDelayControls = false;
  Timer? _countdownTicker;

  @override
  void initState() {
    super.initState();
    _countdownTicker = Timer.periodic(const Duration(milliseconds: 250), (_) {
      final until = controller.duelState.resultsUntilMs;
      if (mounted &&
          controller.duelState.phase == 'RESULTS' &&
          until > 0 &&
          until > DateTime.now().millisecondsSinceEpoch - 400) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _countdownTicker?.cancel();
    super.dispose();
  }

  String _versusLabel(int count) {
    if (count <= 1) return count == 1 ? 'SOLO' : '1v1';
    return List.filled(count, '1').join('v');
  }

  void _copyUrl(BuildContext context, String url, String label) {
    if (url.isEmpty) return;
    Clipboard.setData(ClipboardData(text: url));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已复制$label：$url')),
    );
  }

  Future<void> _launchHostRenderer(BuildContext context) async {
    final url = controller.duelWebStageUrl(obs: false);
    if (url.isEmpty) return;
    if (Platform.isWindows) {
      final ok = await controller.openHostDuelRendererInBrowser(obs: false);
      if (ok && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('已在浏览器打开导播调试舞台'),
          ),
        );
        return;
      }
    }
    if (context.mounted) {
      _copyUrl(context, url, '导播舞台链接');
    }
  }

  @override
  Widget build(BuildContext context) {
    final room = controller.currentRoom;
    if (room == null) return const SizedBox.shrink();

    final duel = controller.duelState;
    final streams = room.streams;
    final isResults = duel.phase == 'RESULTS';
    final isCompact = MediaQuery.sizeOf(context).width < 880;

    return Container(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF060917), Color(0xFF0C1229), Color(0xFF050814)],
        ),
        borderRadius: BorderRadius.circular(widget.isFullScreenRoute ? 0 : 20),
        border: widget.isFullScreenRoute ? null : Border.all(color: AstraColors.borderGlow),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          _buildDuelTopBar(context, room, duel, streams.length, isResults, isCompact),
          Expanded(
            child: Padding(
              padding: EdgeInsets.fromLTRB(isCompact ? 10 : 14, 6, isCompact ? 10 : 14, 10),
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 360),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                transitionBuilder: (child, anim) => FadeTransition(
                  opacity: anim,
                  child: ScaleTransition(
                    scale: Tween<double>(begin: 0.98, end: 1.0).animate(anim),
                    child: child,
                  ),
                ),
                child: isResults
                    ? KeyedSubtree(
                        key: const ValueKey('duel_results_scene'),
                        child: _buildResultsRankingView(duel, isCompact),
                      )
                    : KeyedSubtree(
                        key: const ValueKey('duel_gameplay_scene'),
                        child: Column(
                          children: [
                            Expanded(child: _buildGameplayGrid(context, streams, duel, isCompact)),
                            const SizedBox(height: 10),
                            _buildNowPlayingBar(duel, isCompact),
                          ],
                        ),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDuelTopBar(
    BuildContext context,
    RoomSnapshot room,
    DuelState duel,
    int streamCount,
    bool isResults,
    bool isCompact,
  ) {
    final maxDelay = duel.streamDelaysMs.values.isEmpty
        ? 0
        : duel.streamDelaysMs.values.reduce((a, b) => a > b ? a : b);

    return Container(
      padding: EdgeInsets.symmetric(horizontal: isCompact ? 12 : 16, vertical: 10),
      decoration: const BoxDecoration(
        color: Color(0xCC090F24),
        border: Border(bottom: BorderSide(color: Color(0x33A855F7))),
      ),
      child: Wrap(
        spacing: 10,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        alignment: WrapAlignment.spaceBetween,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.sports_esports_rounded, color: AstraColors.starlightCyan, size: 22),
              const SizedBox(width: 8),
              const Text(
                'ASTRODX 观战模式',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.6,
                  color: AstraColors.stardustPrimary,
                ),
              ),
              const SizedBox(width: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 3),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [Color(0x4438BDF8), Color(0x55A855F7)],
                  ),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: AstraColors.pulsarViolet.withValues(alpha: 0.75)),
                ),
                child: Text(
                  _versusLabel(streamCount),
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1.4,
                    color: Colors.white,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: const Color(0x99101733),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: AstraColors.borderSubtle),
                ),
                child: Text(
                  'ROUND #${duel.roundNumber}',
                  style: AstraTheme.telemetryStyle.copyWith(fontSize: 11.5),
                ),
              ),
              if (maxDelay > 0) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: AstraColors.emeraldSignal.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: AstraColors.emeraldSignal.withValues(alpha: 0.65)),
                  ),
                  child: Text(
                    '⚡ 已自动同步 +${(maxDelay / 1000).toStringAsFixed(2)}s',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: AstraColors.emeraldSignal,
                    ),
                  ),
                ),
              ],
            ],
          ),

          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Builder(builder: (_) {
                final focusId = controller.activeDuelAudioFocusId();
                final focusStream = focusId == null
                    ? null
                    : room.streams.where((s) => s.streamId == focusId).firstOrNull;
                final label = controller.duelSpectatorMuted
                    ? '已静音'
                    : (focusStream != null ? '音频: ${focusStream.publisherName}' : '等待音频');
                return _StageActionChip(
                  icon: controller.duelSpectatorMuted
                      ? Icons.volume_off_rounded
                      : Icons.volume_up_rounded,
                  label: label,
                  accentColor: controller.duelSpectatorMuted
                      ? AstraColors.stardustMuted
                      : AstraColors.starlightCyan,
                  onTap: () => controller.toggleDuelSpectatorMute(),
                );
              }),
              PopupMenuButton<String>(
                tooltip: '复制 OBS 浏览器源',
                color: const Color(0xF50B1128),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: const BorderSide(color: AstraColors.borderGlow),
                ),
                onSelected: (choice) {
                  if (choice == 'obs_all') {
                    _copyUrl(
                      context,
                      controller.duelWebStageUrl(obs: true, useShareableHost: true),
                      '一体化 OBS 舞台源 (画面+同步音频)',
                    );
                  } else if (choice == 'obs_audio') {
                    _copyUrl(
                      context,
                      controller.duelWebStageUrl(audioOnly: true, useShareableHost: true),
                      'OBS 独立同步音频源 (建议 420x110)',
                    );
                  } else if (choice == 'obs_muted') {
                    _copyUrl(
                      context,
                      controller.duelWebStageUrl(obs: true, muteStage: true, useShareableHost: true),
                      'OBS 静音舞台源 (配合独立音频源防重音)',
                    );
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(
                    value: 'obs_all',
                    child: Row(
                      children: [
                        Icon(Icons.cast_connected_rounded, size: 16, color: AstraColors.emeraldSignal),
                        SizedBox(width: 8),
                        Text('复制 OBS 舞台源 (画面+同步主音频)'),
                      ],
                    ),
                  ),
                  PopupMenuItem(
                    value: 'obs_audio',
                    child: Row(
                      children: [
                        Icon(Icons.graphic_eq_rounded, size: 16, color: AstraColors.starlightCyan),
                        SizedBox(width: 8),
                        Text('复制 OBS 独立同步音频源'),
                      ],
                    ),
                  ),
                  PopupMenuItem(
                    value: 'obs_muted',
                    child: Row(
                      children: [
                        Icon(Icons.volume_off_rounded, size: 16, color: AstraColors.stardustSecondary),
                        SizedBox(width: 8),
                        Text('复制 OBS 静音舞台源 (&mute=1)'),
                      ],
                    ),
                  ),
                ],
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                  decoration: BoxDecoration(
                    color: const Color(0xAA101734),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: AstraColors.emeraldSignal.withValues(alpha: 0.45)),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.cast_connected_rounded, size: 14, color: AstraColors.emeraldSignal),
                      SizedBox(width: 5),
                      Text(
                        'OBS 源',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          color: AstraColors.stardustPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              PopupMenuButton<String>(
                tooltip: '异常调试工具',
                color: const Color(0xF50B1128),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: const BorderSide(color: AstraColors.borderGlow),
                ),
                onSelected: (action) {
                  switch (action) {
                    case 'auto_sync':
                      controller.triggerDuelAutoSync();
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('已通知引擎重新执行画面音符流/声纹自动同步...')),
                      );
                      break;
                    case 'toggle_nudge':
                      setState(() => _showDebugDelayControls = !_showDebugDelayControls);
                      break;
                    case 'reset_delays':
                      controller.resetDuelDelays();
                      break;
                    case 'phase_toggle':
                      controller.setDuelPhase(isResults ? 'GAMEPLAY' : 'RESULTS');
                      break;
                    case 'new_round':
                      controller.resetDuelRound();
                      break;
                    case 'open_browser':
                      _launchHostRenderer(context);
                      break;
                  }
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(
                    value: 'auto_sync',
                    child: Row(
                      children: [
                        Icon(Icons.sync_rounded, size: 16, color: AstraColors.emeraldSignal),
                        SizedBox(width: 8),
                        Text('立即重新同步画面 (±10s)'),
                      ],
                    ),
                  ),
                  PopupMenuItem(
                    value: 'toggle_nudge',
                    child: Row(
                      children: [
                        Icon(
                          _showDebugDelayControls ? Icons.visibility_off_rounded : Icons.tune_rounded,
                          size: 16,
                          color: AstraColors.starlightCyan,
                        ),
                        const SizedBox(width: 8),
                        Text(_showDebugDelayControls ? '隐藏手动延迟微调条' : '显示手动延迟微调条'),
                      ],
                    ),
                  ),
                  const PopupMenuItem(
                    value: 'reset_delays',
                    child: Row(
                      children: [
                        Icon(Icons.restore_rounded, size: 16, color: AstraColors.stardustSecondary),
                        SizedBox(width: 8),
                        Text('画面延迟全部归零'),
                      ],
                    ),
                  ),
                  const PopupMenuDivider(),
                  PopupMenuItem(
                    value: 'phase_toggle',
                    child: Row(
                      children: [
                        Icon(
                          isResults ? Icons.grid_view_rounded : Icons.emoji_events_rounded,
                          size: 16,
                          color: AstraColors.supernovaGold,
                        ),
                        const SizedBox(width: 8),
                        Text(isResults ? '切回对决画面' : '查看结算排名页'),
                      ],
                    ),
                  ),
                  const PopupMenuItem(
                    value: 'new_round',
                    child: Row(
                      children: [
                        Icon(Icons.restart_alt_rounded, size: 16, color: AstraColors.pulsarViolet),
                        SizedBox(width: 8),
                        Text('手动重置新一局'),
                      ],
                    ),
                  ),
                  const PopupMenuItem(
                    value: 'open_browser',
                    child: Row(
                      children: [
                        Icon(Icons.open_in_browser_rounded, size: 16, color: AstraColors.starlightCyan),
                        SizedBox(width: 8),
                        Text('在浏览器打开导播台'),
                      ],
                    ),
                  ),
                ],
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                  decoration: BoxDecoration(
                    color: const Color(0xAA101734),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: AstraColors.stardustMuted.withValues(alpha: 0.45)),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.build_circle_outlined, size: 14, color: AstraColors.stardustSecondary),
                      SizedBox(width: 5),
                      Text(
                        '调试',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          color: AstraColors.stardustPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              _StageActionChip(
                icon: Icons.close_rounded,
                label: '退出观战',
                accentColor: AstraColors.redshiftAlert,
                onTap: () => controller.exitDuelSpectatorMode(),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ===========================================================================
  // SCENE 1: Individual Multi-POV Grid + Per-Player Score Bar Beneath Window
  // ===========================================================================
  Widget _buildGameplayGrid(
    BuildContext context,
    List<StreamInfo> streams,
    DuelState duel,
    bool isCompact,
  ) {
    if (streams.isEmpty) {
      return Center(
        child: NebulaGlassCard(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.auto_awesome_rounded, size: 42, color: AstraColors.pulsarViolet),
              const SizedBox(height: 12),
              const Text(
                'AstroDX 全自动观战舞台已就绪',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: Colors.white),
              ),
              const SizedBox(height: 8),
              const Text(
                '等待房间内选手开启屏幕投映（支持 1v1 / 1v1v1 / 1v1v1v1… 自动排版）。\n选手进歌后将全自动识别曲目、同步多路画面延迟、14Hz 实时追踪达成率，并在全员完曲后自动展示 5 秒最终排名！',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: AstraColors.stardustSecondary, height: 1.5),
              ),
              const SizedBox(height: 16),
              AstraGradientButton(
                label: '复制一体化 OBS 直播浏览器源地址',
                icon: Icons.cast_connected_rounded,
                compact: true,
                onPressed: () => _copyUrl(
                  context,
                  controller.duelWebStageUrl(obs: true, useShareableHost: true),
                  '一体化全自动 OBS 浏览器源地址',
                ),
              ),
            ],
          ),
        ),
      );
    }

    // Rank all active streams individually (no teams!)
    final rateEntries = streams.map((s) {
      final res = duel.results[s.streamId];
      final lp = duel.livePlayers[s.streamId];
      final rate = res != null ? res.achievement : (lp != null && lp.rate > 0 ? lp.rate : null);
      return (streamId: s.streamId, rate: rate);
    }).toList()
      ..sort((a, b) => (b.rate ?? -1).compareTo(a.rate ?? -1));

    final rankMap = <String, int>{};
    final double? leaderRate = rateEntries.isNotEmpty ? rateEntries.first.rate : null;
    for (var i = 0; i < rateEntries.length; i++) {
      rankMap[rateEntries[i].streamId] = rateEntries[i].rate != null ? i + 1 : 0;
    }

    final int n = streams.length;
    final int cols = isCompact
        ? (n <= 1 ? 1 : 2)
        : (n == 1 ? 1 : (n <= 2 ? 2 : (n == 3 ? 3 : (n == 4 ? 2 : (n <= 6 ? 3 : 4)))));
    final int rows = (n / cols).ceil();

    return LayoutBuilder(
      builder: (ctx, constraints) {
        const gap = 12.0;
        final cellW = (constraints.maxWidth - gap * (cols - 1)) / cols;
        final cellH = (constraints.maxHeight - gap * (rows - 1)) / rows;
        final aspect = (cellW / cellH).clamp(0.75, 2.6);

        return GridView.builder(
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            crossAxisSpacing: gap,
            mainAxisSpacing: gap,
            childAspectRatio: aspect,
          ),
          itemCount: n,
          itemBuilder: (_, idx) {
            final st = streams[idx];
            final slot = controller.duelSpectators[st.streamId];
            final accent = _duelAccents[idx % _duelAccents.length];
            final rank = rankMap[st.streamId] ?? 0;
            final lp = duel.livePlayers[st.streamId];
            final res = duel.results[st.streamId];
            final rate = res != null ? res.achievement : (lp != null && lp.rate > 0 ? lp.rate : null);
            final delayMs = duel.streamDelaysMs[st.streamId] ?? st.syncDelayMs;
            final pDiff = res?.difficulty.isNotEmpty == true
                ? res!.difficulty
                : (lp?.difficulty ?? '');
            final pLevel = res?.level.isNotEmpty == true
                ? res!.level
                : (lp?.level ?? '');
            final resolvedLv = pLevel.isNotEmpty
                ? pLevel
                : (pDiff.isNotEmpty ? (duel.song?.levels[pDiff] ?? '') : '');
            final hasAudio = (slot?.audioTrack != null) || st.hasAudio;
            final isAudioFocus = hasAudio && controller.activeDuelAudioFocusId() == st.streamId;

            return _DuelPlayerCard(
              stream: st,
              slot: slot,
              accent: accent,
              index: idx,
              rank: rank,
              rate: rate,
              leaderRate: leaderRate,
              difficulty: pDiff,
              level: resolvedLv,
              hasAudio: hasAudio,
              isAudioFocus: isAudioFocus,
              spectatorMuted: controller.duelSpectatorMuted,
              screenState: res != null ? 'RESULT' : (lp?.screenState ?? ''),
              isReconnecting: res == null && (lp?.streamStatus == 'RECONNECTING'),
              delayMs: delayMs,
              showDebugDelays: _showDebugDelayControls,
              onFocusAudio: () => controller.focusDuelAudio(st.streamId),
              onNudgeDelay: (delta) => controller.nudgeDuelStreamDelay(st.streamId, delta),
            );
          },
        );
      },
    );
  }

  // ===========================================================================
  // Bottom Now-Playing Song Bar (All-Difficulty Constants Strip)
  // ===========================================================================
  Set<String> _collectActiveDiffs(DuelState duel) {
    final active = <String>{};
    for (final lp in duel.livePlayers.values) {
      if (lp.difficulty.isNotEmpty) active.add(lp.difficulty);
    }
    for (final r in duel.results.values) {
      if (r.difficulty.isNotEmpty) active.add(r.difficulty);
    }
    if (active.isEmpty && duel.song != null && duel.song!.difficulty.isNotEmpty) {
      active.add(duel.song!.difficulty);
    }
    return active;
  }

  Widget _buildNowPlayingBar(DuelState duel, bool isCompact) {
    final song = duel.song;
    final hasSong = song != null && song.title.isNotEmpty;
    final coverWidget = hasSong ? _buildCoverImage(song.coverUrl, 58) : null;
    final songKey = ValueKey<String>(hasSong ? '${song.chartId}_${song.title}' : 'np_empty');
    final activeDiffs = _collectActiveDiffs(duel);

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 340),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, anim) => FadeTransition(
        opacity: anim,
        child: SlideTransition(
          position: Tween<Offset>(begin: const Offset(0, 0.08), end: Offset.zero).animate(anim),
          child: child,
        ),
      ),
      child: Container(
        key: songKey,
        height: isCompact ? 68 : 74,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: const Color(0xE60A1026),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AstraColors.pulsarViolet.withValues(alpha: 0.45)),
        ),
        child: Row(
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: const Color(0xFF101836),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AstraColors.pulsarViolet.withValues(alpha: 0.7), width: 1.5),
              ),
              clipBehavior: Clip.antiAlias,
              child: coverWidget ??
                  const Center(
                    child: Icon(Icons.music_note_rounded, color: AstraColors.pulsarViolet, size: 26),
                  ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Row(
                    children: [
                      if (hasSong && song.chartType.isNotEmpty) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                          decoration: BoxDecoration(
                            color: song.chartType == 'ST'
                                ? AstraColors.starlightCyan
                                : (song.chartType == 'CUSTOM'
                                    ? AstraColors.pulsarViolet
                                    : const Color(0xFFEC4899)),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            song.chartType,
                            style: const TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w900,
                              color: Colors.white,
                            ),
                          ),
                        ),
                        const SizedBox(width: 7),
                      ],
                      Expanded(
                        child: Text(
                          hasSong ? song.title : '等待玩家进入曲目加载界面（自动识别官方 1,513 曲库）...',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w900,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    hasSong
                        ? '${song.artist.isNotEmpty ? song.artist : "-"}${song.charter.isNotEmpty ? " · Charter: ${song.charter}" : ""}${song.bpm.isNotEmpty ? " · BPM ${song.bpm}" : ""}'
                        : '选手进入歌曲加载界面后自动匹配本地 1,513 谱面库显示曲目详情',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: AstraColors.stardustSecondary),
                  ),
                ],
              ),
            ),
            if (hasSong && (song.levels.isNotEmpty || song.difficulty.isNotEmpty || song.level.isNotEmpty)) ...[
              const SizedBox(width: 10),
              _AllDifficultyStrip(song: song, activeDiffs: activeDiffs, compact: isCompact),
            ],
          ],
        ),
      ),
    );
  }

  // ===========================================================================
  // SCENE 2: Final Settlement Results Ranking & Judgement Breakdown
  // ===========================================================================
  Widget _buildResultsRankingView(DuelState duel, bool isCompact) {
    final entries = duel.results.values.toList()
      ..sort((a, b) {
        final cmp = b.achievement.compareTo(a.achievement);
        if (cmp != 0) return cmp;
        return b.dxScore.compareTo(a.dxScore);
      });

    final song = duel.song;
    return Column(
      children: [
        // Results Song Hero Banner
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: const Color(0xE60B112B),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AstraColors.supernovaGold.withValues(alpha: 0.55)),
          ),
          child: Row(
            children: [
              if (song != null && song.coverUrl.isNotEmpty) ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: _buildCoverImage(song.coverUrl, 60) ?? const SizedBox(width: 60, height: 60),
                ),
                const SizedBox(width: 14),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'ROUND #${duel.roundNumber} · FINAL RANKING',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1.8,
                        color: AstraColors.supernovaGold,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      song != null && song.title.isNotEmpty ? song.title : 'AstroDX 个人对决最终排名',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900, color: Colors.white),
                    ),
                    if (song != null && song.artist.isNotEmpty)
                      Text(
                        '${song.artist}${song.charter.isNotEmpty ? " · Charter: ${song.charter}" : ""}',
                        style: const TextStyle(fontSize: 12.5, color: AstraColors.stardustSecondary),
                      ),
                  ],
                ),
              ),
              if (duel.resultsUntilMs > DateTime.now().millisecondsSinceEpoch) ...[
                Builder(builder: (_) {
                  final remMs = (duel.resultsUntilMs - DateTime.now().millisecondsSinceEpoch).clamp(0, 5000);
                  final secs = (remMs / 1000).ceil();
                  return Container(
                    margin: const EdgeInsets.only(right: 12),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: const Color(0xCC060C1E),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AstraColors.starlightCyan.withValues(alpha: 0.6)),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '${secs}s 后自动返回对决舞台',
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w800,
                            color: AstraColors.starlightCyan,
                          ),
                        ),
                        const SizedBox(height: 4),
                        SizedBox(
                          width: 136,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(999),
                            child: LinearProgressIndicator(
                              value: remMs / 5000.0,
                              minHeight: 4,
                              backgroundColor: const Color(0xFF040713),
                              valueColor: const AlwaysStoppedAnimation<Color>(AstraColors.starlightCyan),
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                }),
              ],
              if (song != null && (song.levels.isNotEmpty || song.difficulty.isNotEmpty || song.level.isNotEmpty))
                _AllDifficultyStrip(song: song, activeDiffs: _collectActiveDiffs(duel), compact: isCompact),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // Ranked Player Cards
        Expanded(
          child: entries.isEmpty
              ? Center(
                  child: NebulaGlassCard(
                    padding: const EdgeInsets.all(24),
                    child: const Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.emoji_events_rounded, size: 42, color: AstraColors.supernovaGold),
                        SizedBox(height: 10),
                        Text(
                          '等待玩家进入结算界面...',
                          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: Colors.white),
                        ),
                        SizedBox(height: 6),
                        Text(
                          '玩家打完歌曲显示结算卡片时，AI 渲染台会自动识别最终达成率与 Critical / Perfect / Great / Good / Miss / Early / Late / DX Score 并实时推送至此！',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 12.5, color: AstraColors.stardustSecondary),
                        ),
                      ],
                    ),
                  ),
                )
              : ListView.separated(
                  itemCount: entries.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (_, idx) {
                    final r = entries[idx];
                    final rank = idx + 1;
                    final topAch = entries.first.achievement;
                    final borderCol = rank == 1
                        ? AstraColors.supernovaGold
                        : (rank == 2
                            ? AstraColors.starlightCyan
                            : (rank == 3 ? AstraColors.pulsarViolet : AstraColors.borderSubtle));
                    final barFrac = r.achievement >= 94.0
                        ? (0.22 + ((r.achievement - 94.0) / 7.0) * 0.78).clamp(0.08, 1.0)
                        : ((r.achievement / 94.0) * 0.22).clamp(0.05, 1.0);

                    return Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [
                            borderCol.withValues(alpha: rank <= 3 ? 0.16 : 0.06),
                            const Color(0xEE0B1026),
                          ],
                        ),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: borderCol.withValues(alpha: rank <= 3 ? 0.8 : 0.35), width: 1.4),
                      ),
                      child: Wrap(
                        spacing: 14,
                        runSpacing: 10,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          // Rank
                          SizedBox(
                            width: 54,
                            child: Column(
                              children: [
                                if (rank == 1)
                                  const Text('👑', style: TextStyle(fontSize: 15)),
                                Text(
                                  '#$rank',
                                  style: TextStyle(
                                    fontSize: 24,
                                    fontWeight: FontWeight.w900,
                                    color: rank <= 3 ? borderCol : AstraColors.stardustSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          // Name & Badge
                          SizedBox(
                            width: isCompact ? 140 : 170,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  r.playerName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w900, color: Colors.white),
                                ),
                                const SizedBox(height: 4),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 4,
                                  children: [
                                    if (r.difficulty.isNotEmpty || (duel.livePlayers[r.streamId]?.difficulty.isNotEmpty ?? false))
                                      _DifficultyBadge(
                                        difficulty: r.difficulty.isNotEmpty
                                            ? r.difficulty
                                            : (duel.livePlayers[r.streamId]?.difficulty ?? ''),
                                        level: r.level.isNotEmpty
                                            ? r.level
                                            : (duel.livePlayers[r.streamId]?.level ?? ''),
                                        compact: true,
                                      ),
                                    if (r.comboBadge.isNotEmpty)
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
                                        decoration: BoxDecoration(
                                          color: r.comboBadge.startsWith('AP')
                                              ? AstraColors.supernovaGold
                                              : (r.comboBadge.startsWith('FC')
                                                  ? AstraColors.emeraldSignal
                                                  : AstraColors.starlightCyan.withValues(alpha: 0.25)),
                                          borderRadius: BorderRadius.circular(5),
                                        ),
                                        child: Text(
                                          r.comboBadge,
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w900,
                                            color: (r.comboBadge.startsWith('AP') || r.comboBadge.startsWith('FC'))
                                                ? AstraColors.abyssVoid
                                                : AstraColors.starlightCyan,
                                          ),
                                        ),
                                      ),
                                    Text(
                                      rank == 1
                                          ? 'WINNER'
                                          : '${(r.achievement - topAch).toStringAsFixed(4)}%',
                                      style: AstraTheme.telemetryStyle.copyWith(
                                        fontSize: 11,
                                        color: rank == 1 ? AstraColors.supernovaGold : AstraColors.stardustMuted,
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          // Achievement + Rank Letter
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '${r.achievement.toStringAsFixed(4)}%',
                                style: AstraTheme.telemetryStyle.copyWith(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w900,
                                  color: Colors.white,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Text(
                                r.rank,
                                style: const TextStyle(
                                  fontSize: 24,
                                  fontWeight: FontWeight.w900,
                                  color: AstraColors.supernovaGold,
                                ),
                              ),
                            ],
                          ),
                          // Judgements + Early/Late + Bar
                          ConstrainedBox(
                            constraints: const BoxConstraints(minWidth: 280, maxWidth: 520),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 4,
                                  children: [
                                    _JudgeChip(label: 'CRIT', count: r.critical, color: const Color(0xFFFACC15)),
                                    _JudgeChip(label: 'PERF', count: r.perfect, color: const Color(0xFFFB923C)),
                                    _JudgeChip(label: 'GRT', count: r.great, color: const Color(0xFFE879F9)),
                                    _JudgeChip(label: 'GOOD', count: r.good, color: const Color(0xFF4ADE80)),
                                    _JudgeChip(label: 'MISS', count: r.miss, color: const Color(0xFF94A3B8)),
                                    _JudgeChip(label: 'E/L', countText: '${r.early}/${r.late}', color: AstraColors.starlightCyan),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(999),
                                  child: LinearProgressIndicator(
                                    value: barFrac,
                                    minHeight: 6,
                                    backgroundColor: const Color(0xFF040713),
                                    valueColor: AlwaysStoppedAnimation<Color>(
                                      rank == 1 ? AstraColors.supernovaGold : AstraColors.starlightCyan,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          // DX Score Badge
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                            decoration: BoxDecoration(
                              color: const Color(0xCC060C1C),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: AstraColors.emeraldSignal.withValues(alpha: 0.6)),
                            ),
                            child: Column(
                              children: [
                                const Text(
                                  'DX SCORE',
                                  style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w800, color: AstraColors.emeraldSignal),
                                ),
                                Text(
                                  '${r.dxScore}',
                                  style: AstraTheme.telemetryStyle.copyWith(fontSize: 16, color: Colors.white),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget? _buildCoverImage(String rawUrl, double size) {
    final resolved = controller.resolveDuelCoverUrl(rawUrl);
    if (resolved.isEmpty) return null;
    if (resolved.startsWith('data:image')) {
      final comma = resolved.indexOf(',');
      if (comma > 0) {
        try {
          final Uint8List bytes = base64Decode(resolved.substring(comma + 1));
          return Image.memory(bytes, width: size, height: size, fit: BoxFit.cover);
        } catch (_) {
          return null;
        }
      }
    }
    return Image.network(
      resolved,
      width: size,
      height: size,
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) => const Center(
        child: Icon(Icons.music_note_rounded, color: AstraColors.pulsarViolet, size: 24),
      ),
    );
  }
}

class _DuelPlayerCard extends StatelessWidget {
  const _DuelPlayerCard({
    required this.stream,
    required this.slot,
    required this.accent,
    required this.index,
    required this.rank,
    required this.rate,
    required this.leaderRate,
    this.difficulty = '',
    this.level = '',
    this.hasAudio = false,
    this.isAudioFocus = false,
    this.spectatorMuted = false,
    required this.screenState,
    this.isReconnecting = false,
    required this.delayMs,
    this.showDebugDelays = false,
    required this.onFocusAudio,
    required this.onNudgeDelay,
  });

  final StreamInfo stream;
  final DuelSpectatorSlot? slot;
  final Color accent;
  final int index;
  final int rank;
  final double? rate;
  final double? leaderRate;
  final String difficulty;
  final String level;
  final bool hasAudio;
  final bool isAudioFocus;
  final bool spectatorMuted;
  final String screenState;
  final bool isReconnecting;
  final int delayMs;
  final bool showDebugDelays;
  final VoidCallback onFocusAudio;
  final ValueChanged<int> onNudgeDelay;

  @override
  Widget build(BuildContext context) {
    final isLeader = rank == 1 && rate != null;
    final borderColor = isLeader ? AstraColors.supernovaGold : accent;
    final effRate = rate ?? 101.0;
    final barProgress = rate == null
        ? 1.0
        : (effRate >= 94.0
            ? (0.24 + ((effRate - 94.0) / 7.0) * 0.76).clamp(0.05, 1.0)
            : ((effRate / 94.0) * 0.24).clamp(0.04, 1.0));

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xEE080D1F),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor.withValues(alpha: isLeader ? 0.9 : 0.6), width: 1.8),
        boxShadow: [
          BoxShadow(
            color: borderColor.withValues(alpha: isLeader ? 0.25 : 0.12),
            blurRadius: 16,
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          // Video Viewport
          Expanded(
            child: GestureDetector(
              onTap: onFocusAudio,
              child: Container(
                color: const Color(0xFF02040B),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (slot != null)
                      RTCVideoView(
                        slot!.renderer,
                        objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
                        filterQuality: FilterQuality.medium,
                      ),
                    IgnorePointer(
                      ignoring: !isReconnecting && slot != null && slot!.connected,
                      child: AnimatedOpacity(
                        duration: const Duration(milliseconds: 280),
                        opacity: (isReconnecting || slot == null || !slot!.connected) ? 1.0 : 0.0,
                        child: Container(
                          color: const Color(0xCC050918),
                          child: Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                SizedBox(
                                  width: 28,
                                  height: 28,
                                  child: CircularProgressIndicator(strokeWidth: 2.5, color: accent),
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  isReconnecting
                                      ? '${stream.publisherName} 画面/识分中断，重连中...'
                                      : '正在同步 ${stream.publisherName} 的画面...',
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w700,
                                    color: AstraColors.stardustPrimary,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                const Text(
                                  '持续检测中，恢复后自动同步进度',
                                  style: TextStyle(fontSize: 11, color: AstraColors.stardustMuted),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    // Top HUD Overlay
                    Positioned(
                      top: 8,
                      left: 10,
                      right: 10,
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                            decoration: BoxDecoration(
                              color: isLeader
                                  ? AstraColors.supernovaGold
                                  : (rank == 2
                                      ? AstraColors.starlightCyan
                                      : const Color(0xCC060A18)),
                              borderRadius: BorderRadius.circular(7),
                              border: Border.all(color: Colors.white.withValues(alpha: 0.22)),
                            ),
                            child: Text(
                              rank > 0 ? '#$rank' : 'P${index + 1}',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w900,
                                color: (isLeader || rank == 2) ? AstraColors.abyssVoid : Colors.white,
                              ),
                            ),
                          ),
                          if (hasAudio) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                              decoration: BoxDecoration(
                                color: isAudioFocus
                                    ? const Color(0xDD0E2A4A)
                                    : const Color(0xCC060A18),
                                borderRadius: BorderRadius.circular(7),
                                border: Border.all(
                                  color: isAudioFocus
                                      ? AstraColors.starlightCyan
                                      : AstraColors.borderSubtle,
                                ),
                              ),
                              child: Text(
                                isAudioFocus
                                    ? (spectatorMuted ? '🔇 已静音' : '🔊 主音频')
                                    : '🔈 点切音',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w800,
                                  color: isAudioFocus
                                      ? AstraColors.starlightCyan
                                      : AstraColors.stardustMuted,
                                ),
                              ),
                            ),
                          ],
                          const Spacer(),
                          if (screenState == 'INTRO' || screenState == 'RESULT') ...[
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                              decoration: BoxDecoration(
                                color: const Color(0xCC0A1024),
                                borderRadius: BorderRadius.circular(7),
                                border: Border.all(
                                  color: screenState == 'RESULT'
                                      ? AstraColors.supernovaGold
                                      : AstraColors.pulsarViolet,
                                ),
                              ),
                              child: Text(
                                screenState == 'RESULT' ? '✓ 已结算' : '♪ 载入中',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w800,
                                  color: screenState == 'RESULT'
                                      ? AstraColors.supernovaGold
                                      : AstraColors.pulsarViolet,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                          ],
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: const Color(0xCC060A18),
                              borderRadius: BorderRadius.circular(7),
                              border: Border.all(
                                color: delayMs > 0
                                    ? AstraColors.emeraldSignal.withValues(alpha: 0.7)
                                    : AstraColors.borderSubtle,
                              ),
                            ),
                            child: Text(
                              delayMs > 0
                                  ? 'SYNC +${(delayMs / 1000).toStringAsFixed(2)}s'
                                  : 'LIVE ${stream.fps}fps',
                              style: AstraTheme.telemetryStyle.copyWith(
                                fontSize: 10.5,
                                color: delayMs > 0
                                    ? AstraColors.emeraldSignal
                                    : AstraColors.stardustSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    // Bottom-left per-player difficulty & level corner badge
                    if (difficulty.isNotEmpty)
                      Positioned(
                        left: 10,
                        bottom: 10,
                        child: _DifficultyBadge(
                          difficulty: difficulty,
                          level: level,
                          compact: true,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),

          // Per-Player Score Bar Directly Underneath This Player's Window!
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 9),
            decoration: const BoxDecoration(
              color: Color(0xF50B1128),
              border: Border(top: BorderSide(color: Color(0x22FFFFFF))),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Container(
                      width: 6,
                      height: 16,
                      decoration: BoxDecoration(
                        color: borderColor,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              stream.publisherName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w900,
                                color: Colors.white,
                              ),
                            ),
                          ),
                          if (rate != null && leaderRate != null) ...[
                            const SizedBox(width: 7),
                            Text(
                              isLeader ? '👑 #1' : '${(rate! - leaderRate!).toStringAsFixed(4)}%',
                              style: AstraTheme.telemetryStyle.copyWith(
                                fontSize: 11,
                                color: isLeader ? AstraColors.supernovaGold : AstraColors.stardustMuted,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    Text(
                      '${effRate.toStringAsFixed(4)}%',
                      style: AstraTheme.telemetryStyle.copyWith(
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                        color: isLeader ? AstraColors.supernovaGold : Colors.white,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    value: barProgress,
                    minHeight: 8,
                    backgroundColor: const Color(0xFF030612),
                    valueColor: AlwaysStoppedAnimation<Color>(borderColor),
                  ),
                ),
                if (showDebugDelays) ...[
                  const SizedBox(height: 5),
                  Row(
                    children: [
                      Text(
                        '同步延迟 ${delayMs}ms',
                        style: const TextStyle(fontSize: 10.5, color: AstraColors.stardustMuted),
                      ),
                      const Spacer(),
                      _MiniNudgeBtn(label: '-200', onTap: () => onNudgeDelay(-200)),
                      const SizedBox(width: 4),
                      _MiniNudgeBtn(label: '-50', onTap: () => onNudgeDelay(-50)),
                      const SizedBox(width: 4),
                      _MiniNudgeBtn(label: '+50', onTap: () => onNudgeDelay(50)),
                      const SizedBox(width: 4),
                      _MiniNudgeBtn(label: '+200', onTap: () => onNudgeDelay(200)),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _StageActionChip extends StatelessWidget {
  const _StageActionChip({
    required this.icon,
    required this.label,
    required this.onTap,
    this.accentColor,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color? accentColor;

  @override
  Widget build(BuildContext context) {
    final c = accentColor ?? AstraColors.starlightCyan;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xAA101734),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: c.withValues(alpha: 0.42)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: c),
            const SizedBox(width: 5),
            Text(
              label,
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
                color: AstraColors.stardustPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniNudgeBtn extends StatelessWidget {
  const _MiniNudgeBtn({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
        decoration: BoxDecoration(
          color: const Color(0xAA141D3D),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: AstraColors.borderSubtle),
        ),
        child: Text(
          label,
          style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: AstraColors.stardustSecondary),
        ),
      ),
    );
  }
}

class _AllDifficultyStrip extends StatelessWidget {
  const _AllDifficultyStrip({
    required this.song,
    required this.activeDiffs,
    this.compact = false,
  });

  final DuelSongInfo song;
  final Set<String> activeDiffs;
  final bool compact;

  static const _order = [
    ('Basic', 'BAS', Color(0xFF22C55E), Colors.white),
    ('Advanced', 'ADV', Color(0xFFF59E0B), Color(0xFF1C1000)),
    ('Expert', 'EXP', Color(0xFFE11D48), Colors.white),
    ('Master', 'MAS', Color(0xFF9333EA), Colors.white),
    ('Re:Master', 'Re:M', Color(0xFFE9D5FF), Color(0xFF3B0764)),
  ];

  @override
  Widget build(BuildContext context) {
    final items = _order.where((o) => song.levels.containsKey(o.$1)).toList();
    if (items.isEmpty) {
      return _DifficultyBadge(difficulty: song.difficulty, level: song.level, compact: compact);
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (int i = 0; i < items.length; i++) ...[
            if (i > 0) const SizedBox(width: 6),
            Builder(builder: (_) {
              final entry = items[i];
              final isPlaying = activeDiffs.contains(entry.$1);
              final lv = song.levels[entry.$1] ?? '';
              return Container(
                padding: EdgeInsets.symmetric(
                  horizontal: compact ? 7 : 10,
                  vertical: compact ? 3 : 5,
                ),
                decoration: BoxDecoration(
                  color: isPlaying ? entry.$3 : const Color(0xCC0D142B),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: entry.$3.withValues(alpha: isPlaying ? 1.0 : 0.55),
                    width: isPlaying ? 1.8 : 1.0,
                  ),
                  boxShadow: isPlaying
                      ? [BoxShadow(color: entry.$3.withValues(alpha: 0.55), blurRadius: 10)]
                      : null,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      entry.$2,
                      style: TextStyle(
                        fontSize: compact ? 8.5 : 9.5,
                        fontWeight: FontWeight.w900,
                        color: isPlaying ? entry.$4 : entry.$3,
                      ),
                    ),
                    Text(
                      lv,
                      style: AstraTheme.telemetryStyle.copyWith(
                        fontSize: compact ? 12 : 14,
                        fontWeight: FontWeight.w900,
                        color: isPlaying ? entry.$4 : Colors.white,
                      ),
                    ),
                  ],
                ),
              );
            }),
          ],
        ],
      ),
    );
  }
}

class _DifficultyBadge extends StatelessWidget {
  const _DifficultyBadge({
    required this.difficulty,
    required this.level,
    this.compact = false,
  });

  final String difficulty;
  final String level;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final d = difficulty.toLowerCase();
    Color bg = const Color(0xFF8B5CF6);
    Color fg = Colors.white;
    if (d.contains('re')) {
      bg = const Color(0xFFE9D5FF);
      fg = const Color(0xFF3B0764);
    } else if (d.contains('exp')) {
      bg = const Color(0xFFE11D48);
    } else if (d.contains('adv')) {
      bg = const Color(0xFFF59E0B);
      fg = const Color(0xFF1C1000);
    } else if (d.contains('bas')) {
      bg = const Color(0xFF16A34A);
    }
    final shortName = difficulty == 'Re:Master'
        ? 'Re:M'
        : (compact ? difficulty.toUpperCase() : (difficulty.isNotEmpty ? difficulty : 'Master'));
    return Container(
      padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 12, vertical: compact ? 3 : 6),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(compact ? 7 : 10),
        boxShadow: [BoxShadow(color: bg.withValues(alpha: 0.45), blurRadius: compact ? 8 : 12)],
      ),
      child: Text(
        '$shortName $level'.trim(),
        style: TextStyle(fontSize: compact ? 11 : 13.5, fontWeight: FontWeight.w900, color: fg),
      ),
    );
  }
}

class _JudgeChip extends StatelessWidget {
  const _JudgeChip({
    required this.label,
    this.count,
    this.countText,
    required this.color,
  });

  final String label;
  final int? count;
  final String? countText;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: const Color(0xCC060916),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800, color: color)),
          const SizedBox(width: 5),
          Text(
            countText ?? '${count ?? 0}',
            style: AstraTheme.telemetryStyle.copyWith(fontSize: 11.5, color: Colors.white),
          ),
        ],
      ),
    );
  }
}
