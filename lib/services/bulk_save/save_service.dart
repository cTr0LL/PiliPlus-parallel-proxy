import 'package:flutter/services.dart' show MethodChannel;
import 'package:get/get.dart';

/// The Android service that lets the queue go on while the app is in the
/// background. See `SaveService.kt`.
abstract final class SaveService {
  static const _channel = MethodChannel('com.example.piliplus/save_service');

  /// Whether the app may leave the foreground without the queue stopping.
  static final isRunning = false.obs;

  /// Starts the service if needed and shows [title] and progress in its
  /// notification. Android only allows starting it while the app is visible.
  static Future<void> update({
    required String title,
    required String text,
    required int done,
    required int total,
  }) async {
    try {
      isRunning.value =
          await _channel.invokeMethod<bool>('update', {
            'title': title,
            'text': text,
            'done': done,
            'total': total,
          }) ??
          false;
    } catch (_) {
      isRunning.value = false;
    }
  }

  /// [message], if given, stays behind as an ordinary notification.
  static Future<void> stop({String? message}) async {
    isRunning.value = false;
    try {
      await _channel.invokeMethod<void>('stop', {'message': message});
    } catch (_) {}
  }
}
