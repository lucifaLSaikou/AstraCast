import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:astracast/core/models/astra_models.dart';
import 'package:astracast/core/protocol/signaling_client.dart';
import 'package:astracast/core/rtc/astracast_controller.dart';
import 'package:astracast/core/rtc/sdp_optimizer.dart';
import 'package:astracast/features/broadcast/source_picker_sheet.dart';
import 'package:astracast/features/settings/settings_view.dart';
import 'package:astracast/main.dart';
import 'package:astracast/theme/astra_theme.dart';

void main() {
  group('SdpOptimizer', () {
    test('prioritizes H264 payloads and injects congestion-friendly bitrate hints', () {
      const sampleSdp = 'v=0\r\n'
          'o=- 123 2 IN IP4 127.0.0.1\r\n'
          's=-\r\n'
          't=0 0\r\n'
          'm=video 9 UDP/TLS/RTP/SAVPF 96 98 102 104\r\n'
          'c=IN IP4 0.0.0.0\r\n'
          'a=rtpmap:96 VP8/90000\r\n'
          'a=rtpmap:98 VP9/90000\r\n'
          'a=rtpmap:102 H264/90000\r\n'
          'a=fmtp:102 level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=42e02a\r\n'
          'a=rtpmap:104 H264/90000\r\n'
          'a=fmtp:104 level-asymmetry-allowed=1;packetization-mode=1;profile-level-id=64002a\r\n';

      final tuned = SdpOptimizer.optimizeVideoSdp(sampleSdp, maxBitrateKbps: 12000);
      expect(tuned, contains('m=video 9 UDP/TLS/RTP/SAVPF 102 104 96 98'));
      expect(tuned, contains('b=AS:12000'));
      expect(tuned, contains('x-google-max-bitrate=12000'));
      expect(tuned, contains('x-google-start-bitrate=4000'));
      expect(tuned, contains('x-google-min-bitrate=1000'));
    });
  });

  group('ParsedInviteLink & SignalingClient', () {
    test('parses valid astra:// invite links', () {
      final link = ParsedInviteLink.tryParse('astra://192.168.1.42:7788/a7k2p9');
      expect(link, isNotNull);
      expect(link!.serverAddress, '192.168.1.42:7788');
      expect(link.roomCode, 'A7K2P9');

      final defaultPort = ParsedInviteLink.tryParse('astra://relay.astracast.dev/xy98z1');
      expect(defaultPort, isNotNull);
      expect(defaultPort!.serverAddress, 'relay.astracast.dev:7788');
      expect(defaultPort.roomCode, 'XY98Z1');

      expect(ParsedInviteLink.tryParse('https://example.com'), isNull);
    });

    test('normalizes WebSocket signaling URIs', () {
      expect(
        SignalingClient.buildWsUri('192.168.1.10').toString(),
        'ws://192.168.1.10:7788/ws',
      );
      expect(
        SignalingClient.buildWsUri('https://relay.example.com:8443').toString(),
        'wss://relay.example.com:8443/ws',
      );
    });
  });

  group('AstraCast Responsive UI & Dialog Regression', () {
    testWidgets('renders desktop starship lobby without overflow', (tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final ctrl = AstraCastController(enableLanRadar: false);
      await tester.pumpWidget(AstraCastApp(controller: ctrl));
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('AstraCast'), findsOneWidget);
      expect(find.text('开启星域主机'), findsOneWidget);
      expect(find.text('接入星域'), findsOneWidget);
      expect(find.text('局域网星域雷达'), findsOneWidget);
      ctrl.dispose();
    });

    testWidgets('renders mobile portrait lobby without overflow', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final ctrl = AstraCastController(enableLanRadar: false);
      await tester.pumpWidget(AstraCastApp(controller: ctrl));
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('AstraCast'), findsOneWidget);
      expect(find.text('局域网星域雷达'), findsOneWidget);
      ctrl.dispose();
    });

    testWidgets('desktop broadcast picker Dialog opens cleanly without RenderViewport intrinsic error',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final ctrl = AstraCastController(enableLanRadar: false);
      await tester.pumpWidget(
        MaterialApp(
          theme: AstraTheme.darkTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => showAstraBroadcastPicker(context, ctrl),
                  child: const Text('OPEN_PICKER'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OPEN_PICKER'));
      await tester.pumpAndSettle();

      expect(find.text('开启星穹屏幕投映'), findsOneWidget);
      expect(find.text('云端丝滑'), findsOneWidget);
      expect(find.text('立即开启星穹投映'), findsOneWidget);
      ctrl.dispose();
    });

    testWidgets('desktop settings Dialog opens cleanly without error', (tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final ctrl = AstraCastController(enableLanRadar: false);
      await tester.pumpWidget(
        MaterialApp(
          theme: AstraTheme.darkTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => showAstraSettings(context, ctrl),
                  child: const Text('OPEN_SETTINGS'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OPEN_SETTINGS'));
      await tester.pumpAndSettle();

      expect(find.text('星穹实验室设置'), findsOneWidget);
      ctrl.dispose();
    });
  });
}
