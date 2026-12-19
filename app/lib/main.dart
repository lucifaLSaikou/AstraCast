import 'package:material_ui/material_ui.dart';

import 'core/rtc/astracast_controller.dart';
import 'features/lobby/lobby_view.dart';
import 'features/room/room_workspace_view.dart';
import 'theme/astra_theme.dart';
import 'theme/astra_widgets.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const AstraCastApp());
}

class AstraCastApp extends StatefulWidget {
  const AstraCastApp({super.key, this.controller});

  final AstraCastController? controller;

  @override
  State<AstraCastApp> createState() => _AstraCastAppState();
}

class _AstraCastAppState extends State<AstraCastApp> {
  late final AstraCastController _controller;
  late final bool _ownsController;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? AstraCastController();
    _controller.initialize(initRenderers: _ownsController);
  }

  @override
  void dispose() {
    if (_ownsController) {
      _controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'AstraCast · 星穹映界',
      debugShowCheckedModeBanner: false,
      theme: AstraTheme.darkTheme(),
      home: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          return Scaffold(
            backgroundColor: AstraColors.abyssVoid,
            body: AstraNebulaBackground(
              ecoPaused: _controller.shouldPauseShader,
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 300),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                child: _controller.connectionState == AstraConnectionState.inRoom &&
                        _controller.currentRoom != null
                    ? RoomWorkspaceView(
                        key: const ValueKey('room'),
                        controller: _controller,
                      )
                    : LobbyView(
                        key: const ValueKey('lobby'),
                        controller: _controller,
                      ),
              ),
            ),
          );
        },
      ),
    );
  }
}
