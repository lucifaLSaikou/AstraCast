import 'dart:io';
import 'package:flutter/services.dart';

/// Platform channel coordinating Android MediaProjection foreground service
/// and iOS ReplayKit Broadcast Upload Extension.
class MobileCaptureChannel {
  static const MethodChannel _channel = MethodChannel('com.astracast/capture');

  /// On Android 14/15, starting a foreground service of type `mediaProjection`
  /// MUST occur before requesting MediaProjection / WebRTC screen capture.
  static Future<bool> prepareMobileScreenCapture({
    required String title,
    required String description,
  }) async {
    if (!Platform.isAndroid && !Platform.isIOS) return true;
    try {
      final ok = await _channel.invokeMethod<bool>('prepareScreenCapture', {
        'title': title,
        'description': description,
      });
      return ok ?? true;
    } catch (_) {
      return true;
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
}
