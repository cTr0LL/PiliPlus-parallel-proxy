/// File and folder names for saved videos and pictures.
///
/// Everything from one user goes into one folder, `<name> [<UID>]`, and every
/// file name ends with an id in brackets. The files therefore stay traceable
/// after they leave the phone, even if a title or a user name changes.
library;

import 'dart:convert' show utf8;

// Characters Windows and Android refuse in file names, mapped to full-width
// look-alikes so a title keeps its meaning instead of losing characters.
const _forbidden = {
  '<': '＜',
  '>': '＞',
  ':': '：',
  '"': '＂',
  '/': '／',
  r'\': '＼',
  '|': '｜',
  '?': '？',
  '*': '＊',
};

final _forbiddenRegex = RegExp(r'[<>:"/\\|?*]');
final _controlRegex = RegExp(r'[\x00-\x1f\x7f]');
final _spaceRegex = RegExp(r'\s+');
// Windows drops trailing dots and spaces; a leading dot hides the file (and a
// whole folder) from Android's gallery.
final _edgeRegex = RegExp(r'^[. ]+|[. ]+$');
final _reservedRegex = RegExp(
  r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)',
  caseSensitive: false,
);

/// [name] made safe to use in a file name on Android and Windows.
///
/// The limit is in UTF-8 bytes because that is what Android counts: 255 per
/// name, which is only 85 Chinese characters.
String safeName(String name, {required int maxBytes, String fallback = ''}) {
  var out = name
      .replaceAll(_controlRegex, ' ')
      .replaceAllMapped(_forbiddenRegex, (m) => _forbidden[m[0]]!)
      .replaceAll(_spaceRegex, ' ')
      .replaceAll(_edgeRegex, '');
  if (utf8.encode(out).length > maxBytes) {
    final kept = StringBuffer();
    var used = 0;
    for (final rune in out.runes) {
      final char = String.fromCharCode(rune);
      used += utf8.encode(char).length;
      if (used > maxBytes) break;
      kept.write(char);
    }
    out = kept.toString().replaceAll(_edgeRegex, '');
  }
  if (out.isEmpty) return fallback;
  return _reservedRegex.hasMatch(out) ? '_$out' : out;
}

/// `喵姐咪咪 [3494352605153351]`
String userFolderName(String name, int mid) {
  final safe = safeName(name, maxBytes: 150);
  return safe.isEmpty ? '[$mid]' : '$safe [$mid]';
}

/// `Title [BV…].mp4`, or `Title - P2 Part name [BV…].mp4` when the video has
/// several parts.
String videoFileName({
  required String title,
  required String bvid,
  int part = 1,
  int partCount = 1,
  String? partTitle,
}) {
  if (partCount <= 1) {
    return '${safeName(title, maxBytes: 200, fallback: '视频')} [$bvid].mp4';
  }
  final name = safeName(title, maxBytes: 115, fallback: '视频');
  final partName = safeName(partTitle ?? '', maxBytes: 85);
  final suffix = partName.isEmpty || partName == name ? '' : ' $partName';
  return '$name - P$part$suffix [$bvid].mp4';
}

/// `喵姐咪咪 2026-12-20 [<post id>] 01.jpg`
String photoFileName({
  required String userName,
  required String postId,
  required int index,
  required String extension,
  DateTime? date,
}) {
  final user = safeName(userName, maxBytes: 120, fallback: '图片');
  final day = date == null ? '' : ' ${_day(date)}';
  final number = (index + 1).toString().padLeft(2, '0');
  return '$user$day [$postId] $number.$extension';
}

/// `喵姐咪咪 [<picture id>].jpg`, for a picture saved on its own, where the post
/// it came from is not known.
String singlePhotoFileName({required String userName, required String url}) {
  final user = safeName(userName, maxBytes: 120, fallback: '图片');
  return '$user [${photoKey(url)}].${photoExtension(url)}';
}

String _day(DateTime d) =>
    '${d.year}-${d.month.toString().padLeft(2, '0')}'
    '-${d.day.toString().padLeft(2, '0')}';

/// Free bytes according to the output of `df -k`, or null if it is not in the
/// expected form.
int? parseFreeSpace(String df) {
  final lines = df.trim().split('\n');
  if (lines.length != 2) return null;
  final fields = lines.last.trim().split(_spaceRegex);
  final kib = fields.length < 6 ? null : int.tryParse(fields[3]);
  return kib == null ? null : kib * 1024;
}

/// The file name part of a picture url, without extension. It is unique per
/// uploaded picture, so it doubles as the key for "already saved".
String photoKey(String url) {
  final file = _fileName(url);
  final dot = file.indexOf('.');
  return dot == -1 ? file : file.substring(0, dot);
}

String photoExtension(String url) {
  final file = _fileName(url);
  final dot = file.lastIndexOf('.');
  final ext = dot == -1 ? '' : file.substring(dot + 1).toLowerCase();
  return RegExp(r'^[a-z0-9]{2,5}$').hasMatch(ext) ? ext : 'jpg';
}

/// The original picture: `…/x.jpg@400w.webp` asks for a shrunken copy.
String originalPhotoUrl(String url) {
  final slash = url.lastIndexOf('/');
  final at = url.indexOf('@', slash + 1);
  return at == -1 ? url : url.substring(0, at);
}

String _fileName(String url) {
  final name = originalPhotoUrl(url).split('?').first;
  return name.substring(name.lastIndexOf('/') + 1);
}

final _ownedPhotoRegex = RegExp(r'^[0-9a-f]{32}([1-9]\d{0,19})$');

/// Who uploaded a picture, when its name says so. bilibili names pictures in
/// posts and comments as a 32-character hash followed by the uploader's UID.
int? photoOwner(String url) {
  if (!url.contains('/bfs/new_dyn/')) return null;
  final digits = _ownedPhotoRegex.firstMatch(photoKey(url))?.group(1);
  return digits == null ? null : int.tryParse(digits);
}
