import 'dart:async';
import 'dart:io';

import 'package:PiliPlus/plugin/bulk_save/file_fetcher.dart';
import 'package:PiliPlus/plugin/bulk_save/saved_record.dart';
import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/services/bulk_save/save_job.dart';
import 'package:PiliPlus/services/bulk_save/save_service.dart';
import 'package:PiliPlus/utils/extension/file_ext.dart';
import 'package:PiliPlus/utils/path_utils.dart';
import 'package:PiliPlus/utils/permission_handler.dart';
import 'package:flutter/foundation.dart' show debugPrint, kDebugMode;
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:path/path.dart' as path;
import 'package:wakelock_plus/wakelock_plus.dart';

/// Works through the save queue: one video at a time, a few pictures at once.
/// It keeps going when the pages that filled it are closed.
abstract final class BulkSaver {
  static final jobs = <SaveJob>[].obs;

  /// Why the queue has stopped, if it has: the phone is nearly full, or several
  /// failures in a row, which means that bilibili or the network is refusing us
  /// and hammering on would only make it worse.
  static final pauseReason = RxnString();

  /// Goes up by one whenever something has been saved.
  static final finished = 0.obs;

  static const _maxFailuresInARow = 3;
  static const _photoWorkers = 3;

  static final _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15);
  static final _root = Directory(path.join(appSupportDirPath, 'bulk_save_tmp'));

  static Future<void>? _ready;
  static int _videosRunning = 0;
  static int _photosRunning = 0;
  static int _failuresInARow = 0;
  static int _folder = 0;
  static int _savedThisRun = 0;

  static bool get _isBusy => _videosRunning + _photosRunning > 0;

  static bool isUnfinished(SaveJob job) => switch (job.status.value) {
    SaveStatus.waiting || SaveStatus.running => true,
    SaveStatus.done || SaveStatus.failed => false,
  };

  /// Queues [added], leaving out what is already waiting. Returns how many
  /// were queued.
  static int add(Iterable<SaveJob> added) {
    final queued = {
      for (final job in jobs)
        if (isUnfinished(job)) job.key,
    };
    final fresh = [
      for (final job in added)
        if (queued.add(job.key)) job,
    ];
    jobs.addAll(fresh);
    // Only for showing the progress; saving works without it.
    Permission.notification.request().ignore();
    resume();
    return fresh.length;
  }

  static void resume() {
    pauseReason.value = null;
    _failuresInARow = 0;
    _pump();
  }

  static void retryFailed() {
    for (final job in jobs) {
      if (job.status.value == SaveStatus.failed) {
        job
          ..note.value = ''
          ..progress.value = 0
          ..status.value = SaveStatus.waiting;
      }
    }
    resume();
  }

  static void cancel(SaveJob job) {
    job.isCancelled = true;
    jobs.remove(job);
  }

  static void cancelUnfinished() {
    for (final job in jobs) {
      if (isUnfinished(job)) job.isCancelled = true;
    }
    jobs.removeWhere(isUnfinished);
  }

  static void clearFinished() => jobs.removeWhere((job) => !isUnfinished(job));

  static void _pump() {
    if (pauseReason.value != null) return;
    for (final job in jobs) {
      if (job.status.value != SaveStatus.waiting) continue;
      switch (job) {
        case VideoJob() when _videosRunning < 1:
          _videosRunning++;
          _run(job).whenComplete(() => _videosRunning--).whenComplete(_next);
        case PhotoJob() when _photosRunning < _photoWorkers:
          _photosRunning++;
          _run(job).whenComplete(() => _photosRunning--).whenComplete(_next);
        default:
      }
      if (_videosRunning >= 1 && _photosRunning >= _photoWorkers) break;
    }
  }

  static void _next() {
    _pump();
    if (_isBusy) return;
    if (PlPlayerController.getPlayerStatusIfExists()?.isPlaying != true) {
      WakelockPlus.disable();
    }
    final saved = _savedThisRun;
    _savedThisRun = 0;
    final message = switch (pauseReason.value) {
      final reason? => '已暂停保存：$reason',
      _ when saved > 0 => '已保存 $saved 项到相册',
      _ => null,
    };
    final isVisible =
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    SaveService.stop(message: isVisible ? null : message);
    if (isVisible && message != null) SmartDialog.showToast(message);
  }

  /// Keeps Android from freezing the app once it is no longer in front. If the
  /// service for that will not start, at least keeps the screen on.
  static Future<void> _stayAwake(SaveJob job) async {
    await SaveService.update(
      title: '正在保存到相册',
      text: job.title,
      done: jobs.where((job) => !isUnfinished(job)).length,
      total: jobs.length,
    );
    if (!SaveService.isRunning.value && _isBusy) await WakelockPlus.enable();
  }

  // Never throws.
  static Future<void> _run(SaveJob job) async {
    job.status.value = SaveStatus.running;
    unawaited(_stayAwake(job));
    final dir = Directory(path.join(_root.path, '${_folder++}'));
    try {
      await (_ready ??= _prepare());
      await dir.create(recursive: true);
      await job.run(_client, dir);
      _failuresInARow = 0;
      _savedThisRun++;
      job
        ..progress.value = 1
        ..note.value = ''
        ..status.value = SaveStatus.done;
      finished.value++;
    } on SaveCancelled {
      // Already taken off the list.
    } on SaveNoSpace catch (e) {
      job
        ..note.value = ''
        ..status.value = SaveStatus.waiting;
      pauseReason.value = e.message;
    } catch (e, s) {
      if (kDebugMode) debugPrint('save failed: $e\n$s');
      job
        ..note.value = _explain(e)
        ..status.value = SaveStatus.failed;
      if (e is! SaveUnavailable &&
          !job.isCancelled &&
          ++_failuresInARow >= _maxFailuresInARow) {
        pauseReason.value = '连续失败，请检查网络或稍后再试';
      }
    } finally {
      await dir.tryDel(recursive: true);
    }
  }

  static Future<void> _prepare() async {
    try {
      await SavedRecord.open();
      // Left over if the app was closed while saving.
      if (_root.existsSync()) await _root.tryDel(recursive: true);
    } catch (_) {
      _ready = null;
      rethrow;
    }
  }

  // Never shows the exception itself where it could contain a signed url.
  static String _explain(Object error) => switch (error) {
    SaveException(:final message) => message,
    FileSystemException(osError: OSError(errorCode: 28)) => '手机存储空间不足',
    FileSystemException(:final message) => '写入文件失败：$message',
    TimeoutException() => '下载超时',
    HttpException(:final message) => '下载失败：$message',
    SocketException() || HandshakeException() => '网络连接失败',
    _ => '保存失败：${error.runtimeType}',
  };
}
