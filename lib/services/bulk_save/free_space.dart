import 'dart:io';

import 'package:PiliPlus/plugin/bulk_save/save_names.dart' show parseFreeSpace;
import 'package:PiliPlus/utils/path_utils.dart';

abstract final class FreeSpace {
  /// Never filled: Android and other apps misbehave when storage runs out.
  static const reserve = 1 << 30;

  /// Free bytes on the phone, or null if that cannot be found out.
  static Future<int?> read() async {
    try {
      final result = await Process.run('df', ['-k', appSupportDirPath]);
      return parseFreeSpace(result.stdout as String);
    } catch (_) {
      return null;
    }
  }

  static String format(int bytes) =>
      '${(bytes / (1 << 30)).toStringAsFixed(1)} GB';
}
