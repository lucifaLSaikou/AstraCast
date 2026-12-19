import 'package:material_ui/material_ui.dart';

import '../../core/models/astra_models.dart';
import '../../core/rtc/astracast_controller.dart';
import '../../theme/astra_theme.dart';

/// 房间实时聊天室 & KOA 3rd 比赛指令控制台（支持 !pool / !ban / !pick / !status）
class RoomChatPanel extends StatefulWidget {
  const RoomChatPanel({
    super.key,
    required this.controller,
    this.isSheet = false,
  });

  final AstraCastController controller;
  final bool isSheet;

  @override
  State<RoomChatPanel> createState() => _RoomChatPanelState();
}

class _RoomChatPanelState extends State<RoomChatPanel> {
  final TextEditingController _inputCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();
  int _lastCount = 0;

  @override
  void initState() {
    super.initState();
    widget.controller.setChatVisibility(true);
    _lastCount = widget.controller.chatMessages.length;
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
  }

  @override
  void didUpdateWidget(covariant RoomChatPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final count = widget.controller.chatMessages.length;
    if (count != _lastCount) {
      _lastCount = count;
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
    }
  }

  @override
  void dispose() {
    widget.controller.setChatVisibility(false);
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _scrollToBottom() {
    if (!_scrollCtrl.hasClients) return;
    _scrollCtrl.animateTo(
      _scrollCtrl.position.maxScrollExtent,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  void _send() {
    final txt = _inputCtrl.text.trim();
    if (txt.isEmpty) return;
    widget.controller.sendChatMessage(txt);
    _inputCtrl.clear();
  }

  void _insertOrSendCommand(String cmd, {bool sendNow = false}) {
    if (sendNow) {
      widget.controller.sendChatMessage(cmd);
      return;
    }
    _inputCtrl.text = cmd;
    _inputCtrl.selection = TextSelection.collapsed(offset: cmd.length);
  }

  String _formatTime(int tsMs) {
    if (tsMs <= 0) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(tsMs);
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    final s = dt.second.toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final messages = widget.controller.chatMessages;
        if (messages.length != _lastCount) {
          _lastCount = messages.length;
          WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 快捷比赛指令条
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                _CmdChip(
                  label: '!pool 图池',
                  color: AstraColors.starlightCyan,
                  onTap: () => _insertOrSendCommand('!pool', sendNow: true),
                ),
                _CmdChip(
                  label: '!status 赛况',
                  color: AstraColors.pulsarViolet,
                  onTap: () => _insertOrSendCommand('!status', sendNow: true),
                ),
                _CmdChip(
                  label: '!ban 禁用',
                  color: AstraColors.redshiftAlert,
                  onTap: () => _insertOrSendCommand('!ban ', sendNow: false),
                ),
                _CmdChip(
                  label: '!help',
                  color: AstraColors.supernovaGold,
                  onTap: () => _insertOrSendCommand('!help', sendNow: true),
                ),
              ],
            ),
            const SizedBox(height: 10),

            // 聊天消息流
            Expanded(
              child: messages.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: const [
                            Icon(
                              Icons.forum_outlined,
                              size: 32,
                              color: AstraColors.stardustMuted,
                            ),
                            SizedBox(height: 8),
                            Text(
                              '星域聊天室已就绪',
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: AstraColors.stardustSecondary,
                              ),
                            ),
                            SizedBox(height: 4),
                            Text(
                              '输入 !pool 查看当前可 Ban 谱面编号\n输入 !ban 1 或 !ban 曲名 直接禁用谱面',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: AstraColors.stardustMuted,
                                height: 1.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  : ListView.separated(
                      controller: _scrollCtrl,
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      itemCount: messages.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (ctx, idx) {
                        final m = messages[idx];
                        final isMe = m.senderPeerId == widget.controller.peerId && !m.isSystem;
                        return _ChatBubble(
                          msg: m,
                          isMe: isMe,
                          timeText: _formatTime(m.timestampMs),
                        );
                      },
                    ),
            ),
            const SizedBox(height: 10),

            // 底部输入框
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _inputCtrl,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _send(),
                    style: const TextStyle(fontSize: 13),
                    decoration: InputDecoration(
                      hintText: '发消息或输入 !ban <编号/曲名>',
                      hintStyle: const TextStyle(fontSize: 12, color: AstraColors.stardustMuted),
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      filled: true,
                      fillColor: const Color(0x88070B1A),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: AstraColors.borderSubtle),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: AstraColors.borderSubtle),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(color: AstraColors.starlightCyan),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  height: 38,
                  width: 38,
                  child: FilledButton(
                    onPressed: _send,
                    style: FilledButton.styleFrom(
                      padding: EdgeInsets.zero,
                      backgroundColor: AstraColors.starlightCyan,
                      foregroundColor: AstraColors.abyssVoid,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    child: const Icon(Icons.send_rounded, size: 18),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

class _CmdChip extends StatelessWidget {
  const _CmdChip({
    required this.label,
    required this.color,
    required this.onTap,
  });

  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: 0.45)),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: color,
          ),
        ),
      ),
    );
  }
}

class _ChatBubble extends StatelessWidget {
  const _ChatBubble({
    required this.msg,
    required this.isMe,
    required this.timeText,
  });

  final RoomChatMessage msg;
  final bool isMe;
  final String timeText;

  @override
  Widget build(BuildContext context) {
    final isCmd = msg.text.startsWith('!') || msg.text.startsWith('！') || msg.text.startsWith('/');

    if (msg.isSystem) {
      final accent = msg.side == 'RED'
          ? AstraColors.redshiftAlert
          : (msg.side == 'BLUE' ? AstraColors.starlightCyan : AstraColors.pulsarViolet);
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: accent.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: accent.withValues(alpha: 0.5)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.auto_awesome_rounded, size: 13, color: accent),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    msg.senderName,
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: accent),
                  ),
                ),
                Text(timeText, style: const TextStyle(fontSize: 10, color: AstraColors.stardustMuted)),
              ],
            ),
            const SizedBox(height: 4),
            SelectableText(
              msg.text,
              style: const TextStyle(fontSize: 12, color: AstraColors.stardustPrimary, height: 1.4),
            ),
          ],
        ),
      );
    }

    final align = isMe ? CrossAxisAlignment.end : CrossAxisAlignment.start;
    final bgColor = isMe
        ? AstraColors.starlightCyan.withValues(alpha: 0.16)
        : const Color(0x88090F26);
    final borderColor = isCmd
        ? AstraColors.supernovaGold.withValues(alpha: 0.55)
        : (isMe ? AstraColors.starlightCyan.withValues(alpha: 0.45) : AstraColors.borderSubtle);

    return Column(
      crossAxisAlignment: align,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                msg.senderName,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: isMe ? AstraColors.starlightCyan : AstraColors.stardustSecondary,
                ),
              ),
              const SizedBox(width: 6),
              Text(timeText, style: const TextStyle(fontSize: 10, color: AstraColors.stardustMuted)),
            ],
          ),
        ),
        const SizedBox(height: 3),
        Container(
          constraints: const BoxConstraints(maxWidth: 250),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: borderColor),
          ),
          child: SelectableText(
            msg.text,
            style: TextStyle(
              fontSize: 12.5,
              color: isCmd ? AstraColors.supernovaGold : AstraColors.stardustPrimary,
              fontWeight: isCmd ? FontWeight.w700 : FontWeight.w400,
              height: 1.38,
            ),
          ),
        ),
      ],
    );
  }
}
