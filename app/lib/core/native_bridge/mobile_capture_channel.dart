import 'dart:io';
import 'package:flutter/services.dart';

/// Platform channel coordinating Android MediaProjection + AudioPlaybackCapture native service,
/// iOS ReplayKit Broadcast Upload Extension, and Windows/Android/iOS OS-level notifications.
class MobileCaptureChannel {
  static const MethodChannel _channel = MethodChannel('com.astracast/capture');

  static void setNativeBroadcastStoppedHandler(void Function(String reason)? handler) {
    if (!Platform.isAndroid) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onNativeBroadcastStopped') {
        final args = call.arguments as Map?;
        final reason = args?['reason']?.toString() ?? 'stopped';
        handler?.call(reason);
      }
    });
  }

  /// On Android 14/15 fallback WebRTC flow, this MUST be called AFTER Helper.requestCapturePermission()
  /// succeeds (so `android:project_media` is granted) and BEFORE getDisplayMedia().
  static Future<bool> prepareMobileScreenCapture({
    required String title,
    required String description,
  }) async {
    if (!Platform.isAndroid && !Platform.isIOS) return true;
    final ok = await _channel.invokeMethod<bool>('prepareScreenCapture', {
      'title': title,
      'description': description,
    });
    return ok ?? false;
  }

  /// Requests Android RECORD_AUDIO permission required by `AudioPlaybackCapture` API 29+.
  static Future<bool> requestAudioCapturePermission() async {
    if (!Platform.isAndroid) return true;
    try {
      final ok = await _channel.invokeMethod<bool>('requestAudioCapturePermission');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Launches Android API 29+ single-token MediaProjection native H.264 + AudioPlaybackCapture Opus pipeline.
  static Future<Map<String, dynamic>> startNativeAndroidBroadcast({
    required String host,
    required int port,
    required String token,
    required int width,
    required int height,
    required int fps,
    required int bitrateKbps,
    required bool captureAudio,
    required String title,
    required String description,
  }) async {
    if (!Platform.isAndroid) return const {'ok': false, 'reason': 'not_android'};
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'startNativeAndroidBroadcast',
        {
          'host': host,
          'port': port,
          'token': token,
          'width': width,
          'height': height,
          'fps': fps,
          'bitrateKbps': bitrateKbps,
          'captureAudio': captureAudio,
          'title': title,
          'description': description,
        },
      );
      return res ?? const {'ok': false, 'reason': 'empty_response'};
    } catch (e) {
      return {'ok': false, 'reason': e.toString()};
    }
  }

  /// Stops Android native hardware capture service cleanly.
  static Future<void> stopNativeAndroidBroadcast() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('stopNativeAndroidBroadcast');
    } catch (_) {}
  }

  /// Returns true when the iOS app embeds `AstraBroadcastExtension.appex`.
  static Future<bool> isIosBroadcastExtensionReady() async {
    if (!Platform.isIOS) return false;
    try {
      final ready = await _channel.invokeMethod<bool>('checkIosBroadcastReady');
      return ready ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Triggers the native iOS RPSystemBroadcastPickerView modal so the user can
  /// launch AstraBroadcastExtension with one tap.
  static Future<bool> showIosBroadcastPicker() async {
    if (!Platform.isIOS) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('showIosBroadcastPicker');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Stops Android foreground capture notification or cleans up iOS broadcast state.
  static Future<void> stopMobileScreenCapture() async {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    try {
      await _channel.invokeMethod<void>('stopScreenCapture');
    } catch (_) {}
  }

  /// Checks OS notification authorization status:
  /// returns `granted` | `channel_muted` | `denied` | `not_determined`.
  static Future<String> checkNotificationPermission() async {
    if (!Platform.isAndroid && !Platform.isIOS && !Platform.isWindows) {
      return 'granted';
    }
    try {
      final res = await _channel.invokeMethod<String>('checkNotificationPermission');
      return res ?? 'not_determined';
    } catch (_) {
      return 'not_determined';
    }
  }

  /// Requests OS notification permission on Android 13+ / iOS / Windows.
  static Future<bool> requestNotificationPermission() async {
    if (!Platform.isAndroid && !Platform.isIOS && !Platform.isWindows) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('requestNotificationPermission');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Opens OS notification settings (on Android 8+, opens the exact duel alert channel!).
  static Future<bool> openNotificationSettings() async {
    if (!Platform.isAndroid && !Platform.isIOS && !Platform.isWindows) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('openNotificationSettings');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Posts a high-priority OS-level heads-up / banner / Toast duel stage notification.
  static Future<void> showDuelNotice({
    String id = '',
    required String title,
    required String body,
  }) async {
    if (!Platform.isAndroid && !Platform.isIOS && !Platform.isWindows) return;
    try {
      await _channel.invokeMethod<void>('showDuelNotice', {
        'id': id,
        'title': title,
        'body': body,
      });
    } catch (_) {}
  }
}
