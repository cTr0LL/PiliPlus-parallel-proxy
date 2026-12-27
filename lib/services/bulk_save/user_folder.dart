import 'package:PiliPlus/common/constants.dart';
import 'package:PiliPlus/http/member.dart';
import 'package:PiliPlus/plugin/bulk_save/save_names.dart';
import 'package:PiliPlus/plugin/bulk_save/saved_record.dart';

abstract final class UserFolder {
  /// The current name of user [mid], or null if it cannot be looked up.
  static Future<String?> nameOf(int mid) async {
    try {
      final res = await MemberHttp.memberCardInfo(mid: mid);
      final name = res.dataOrNull?.card?.name;
      return name == null || name.isEmpty ? null : name;
    } catch (_) {
      return null;
    }
  }

  /// Album and file name for a picture saved on its own, or null when its
  /// uploader is unknown, as with video covers.
  static Future<({String album, String name})?> forPhoto(String url) async {
    final mid = photoOwner(url);
    if (mid == null) return null;
    try {
      await SavedRecord.open();
      var folder = SavedRecord.knownFolder(mid);
      if (folder == null) {
        final name = await nameOf(mid);
        if (name == null) return null;
        folder = SavedRecord.folderFor(mid, name);
      }
      final suffix = ' [$mid]';
      return (
        album: 'Pictures/${Constants.appName}/$folder',
        name: singlePhotoFileName(
          userName: folder.endsWith(suffix)
              ? folder.substring(0, folder.length - suffix.length)
              : folder,
          url: url,
        ),
      );
    } catch (_) {
      return null;
    }
  }
}
