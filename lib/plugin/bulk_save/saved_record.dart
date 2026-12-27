import 'package:PiliPlus/plugin/bulk_save/save_names.dart';
import 'package:hive_ce/hive.dart';

/// What has been saved from a video: when, how good, and which of its parts.
typedef SavedVideo = ({DateTime time, int quality, List<int> cids, int parts});

/// Remembers what has been saved, independently of the files themselves, so
/// moving them to a computer or deleting them does not make the app forget.
abstract final class SavedRecord {
  static const _boxName = 'bulkSave';
  static const _video = 'v:';
  static const _photo = 'p:';
  static const _user = 'u:';
  static const _quality = 's:quality';

  static Box<dynamic>? _box;
  static Future<Box<dynamic>>? _opening;

  /// Must complete before anything else here is used. Cheap to call again.
  static Future<void> open() async {
    if (_box != null) return;
    try {
      _box = await (_opening ??= Hive.openBox<dynamic>(_boxName));
    } catch (_) {
      _opening = null;
      rethrow;
    }
  }

  static Box<dynamic> get _data =>
      _box ?? (throw StateError('SavedRecord.open() has not completed'));

  static SavedVideo? video(String bvid) {
    if (_data.get('$_video$bvid') case final Map map) {
      return (
        time: DateTime.fromMillisecondsSinceEpoch(map['t'] as int),
        quality: map['q'] as int,
        cids: (map['cids'] as List).cast<int>(),
        parts: map['n'] as int,
      );
    }
    return null;
  }

  /// Whether every part is saved. [firstCid] is the first part's current id:
  /// an uploader who replaces a video keeps its BV number but not that id, so
  /// the new version counts as not saved yet.
  static bool isVideoSaved(String bvid, {int? firstCid}) {
    final saved = video(bvid);
    return saved != null &&
        saved.cids.length >= saved.parts &&
        (firstCid == null || saved.cids.contains(firstCid));
  }

  /// Records one finished part. [cids] are all the parts the video has now;
  /// ids left over from a replaced version are dropped.
  static Future<void> addVideoPart(
    String bvid, {
    required int cid,
    required List<int> cids,
    required int quality,
    DateTime? time,
  }) => _data.put('$_video$bvid', {
    't': (time ?? DateTime.now()).millisecondsSinceEpoch,
    'q': quality,
    'cids': [
      ...{...?video(bvid)?.cids.where(cids.contains), cid},
    ],
    'n': cids.length,
  });

  static bool isPhotoSaved(String url) =>
      _data.containsKey('$_photo${photoKey(url)}');

  static Future<void> addPhoto(String url, {DateTime? time}) => _data.put(
    '$_photo${photoKey(url)}',
    (time ?? DateTime.now()).millisecondsSinceEpoch,
  );

  static String? knownFolder(int mid) => _data.get('$_user$mid') as String?;

  /// The folder for a user. The first name seen is kept, so someone renaming
  /// themselves does not split their files across two folders.
  static String folderFor(int mid, String name) {
    if (knownFolder(mid) case final known?) return known;
    final folder = userFolderName(name, mid);
    if (name.isNotEmpty) _data.put('$_user$mid', folder);
    return folder;
  }

  static int? get quality => _data.get(_quality) as int?;
  static set quality(int? value) => _data.put(_quality, value);

  static Map<String, dynamic> toJson() {
    Map<String, dynamic> section(String prefix) => {
      for (final key in _data.keys.cast<String>())
        if (key.startsWith(prefix))
          key.substring(prefix.length): _data.get(key),
    };
    return {
      'version': 1,
      'videos': section(_video),
      'photos': section(_photo),
      'users': section(_user),
    };
  }

  /// Adds a backup to the current record. Nothing already recorded is lost.
  static Future<void> importJson(Map<String, dynamic> json) async {
    if (json['version'] != 1 || json['videos'] is! Map) {
      throw const FormatException('不是保存记录');
    }
    final merged = <String, dynamic>{};
    for (final MapEntry(:key, :value) in (json['videos'] as Map).entries) {
      final bvid = key as String;
      final map = value as Map;
      final saved = video(bvid);
      final cids = (map['cids'] as List).cast<int>();
      final time = map['t'] as int;
      if (saved != null &&
          (saved.cids.length >= cids.length ||
              saved.time.millisecondsSinceEpoch >= time)) {
        continue;
      }
      merged['$_video$bvid'] = {
        't': time,
        'q': map['q'] as int,
        'cids': cids,
        'n': map['n'] as int,
      };
    }
    for (final (prefix, section) in [
      (_photo, json['photos']),
      (_user, json['users']),
    ]) {
      if (section is! Map) continue;
      for (final MapEntry(:key, :value) in section.entries) {
        final id = '$prefix$key';
        if (!_data.containsKey(id)) merged[id] = value;
      }
    }
    await _data.putAll(merged);
  }
}
