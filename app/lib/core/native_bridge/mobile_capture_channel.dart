import 'dart:io';
import 'package:flutter/services.dart';

/// Platform channel coordinating Android MediaProjection foreground service
/// and iOS ReplayKit Broadcast Upload Extension.
class MobileCaptureChannel {
  static const MethodChannel _channel = MethodChannel('com.astracast/capture');

  /// On Android 14/15, this MUST be called AFTER Helper.requestCapturePermission()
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

  /// Returns true when the iOS app embeds `AstraBroadcastExtension.appex`.
  /// Because AstraCast uses loopback config + direct VideoToolbox TCP ingest,
  /// NO App Group entitlement is required — works on Free Apple ID sideloading!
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

  /// Requests OS notification permission on Android 13+ / iOS so duel stage alerts display.
  static Future<bool> requestNotificationPermission() async {
    if (!Platform.isAndroid && !Platform.isIOS) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('requestNotificationPermission');
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Posts a high-priority heads-up duel stage notification on Android / iOS.
  static Future<void> showDuelNotice({
    required String title,
    required String body,
  }) async {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    try {
      await _channel.invokeMethod<void>('showDuelNotice', {
        'title': title,
        'body': body,
      });
    } catch (_) {}
  }
}
