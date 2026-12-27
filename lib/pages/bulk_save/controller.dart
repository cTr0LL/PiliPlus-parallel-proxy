import 'dart:async';

import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/member.dart';
import 'package:PiliPlus/models_new/space/space_archive/item.dart';
import 'package:PiliPlus/plugin/bulk_save/save_names.dart';
import 'package:PiliPlus/plugin/bulk_save/saved_record.dart';
import 'package:PiliPlus/services/bulk_save/bulk_saver.dart';
import 'package:PiliPlus/services/bulk_save/free_space.dart';
import 'package:PiliPlus/services/bulk_save/post_photos.dart';
import 'package:PiliPlus/services/bulk_save/save_job.dart';
import 'package:PiliPlus/services/bulk_save/user_folder.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier;

/// Lists everything one user has posted, page by page, and keeps track of what
/// is ticked. New items start ticked unless they have been saved before.
abstract class BulkPickController<T> extends ChangeNotifier {
  BulkPickController({required this.mid, required String? userName})
    : userName = userName ?? '' {
    _sub = BulkSaver.finished.listen((_) => _readFreeSpace());
    _readFreeSpace();
    load();
  }

  final int mid;
  String userName;

  final items = <T>[];
  int? total;

  /// Free space on the phone, in bytes.
  int? freeSpace;
  bool isLoading = false;
  bool isEnd = false;
  String? error;

  final _picked = <String>{};
  final _seen = <String>{};
  bool _pickNew = true;
  bool _stopRequested = false;
  bool _isDisposed = false;
  late final StreamSubscription<int> _sub;

  /// Time between pages, so that a long list does not look like an attack.
  Duration get pause;

  String keyOf(T item);
  bool isSaved(T item);
  bool canPick(T item) => true;
  SaveJob jobFor(T item);
  Future<({List<T> items, bool hasMore})> fetchPage();

  int get pickedCount => _picked.length;
  bool isPicked(T item) => _picked.contains(keyOf(item));

  void toggle(T item) {
    if (!canPick(item)) return;
    final key = keyOf(item);
    if (!_picked.remove(key)) _picked.add(key);
    _notify();
  }

  /// Ticks everything not saved yet, including what is still being loaded.
  void pickUnsaved() {
    _pickNew = true;
    _picked.addAll([
      for (final item in items)
        if (canPick(item) && !isSaved(item)) keyOf(item),
    ]);
    _notify();
  }

  void pickNone() {
    _pickNew = false;
    _picked.clear();
    _notify();
  }

  Future<void> load() async {
    if (isLoading || isEnd) return;
    isLoading = true;
    _stopRequested = false;
    error = null;
    try {
      await SavedRecord.open();
      if (userName.isEmpty) userName = await UserFolder.nameOf(mid) ?? '';
      while (true) {
        final page = await fetchPage();
        if (_isDisposed) return;
        for (final item in page.items) {
          final key = keyOf(item);
          if (!_seen.add(key)) continue;
          items.add(item);
          if (_pickNew && canPick(item) && !isSaved(item)) _picked.add(key);
        }
        isEnd = !page.hasMore;
        if (isEnd || _stopRequested) break;
        _notify();
        await Future<void>.delayed(pause);
        if (_isDisposed || _stopRequested) break;
      }
    } on SaveException catch (e) {
      error = e.message;
    } catch (e) {
      error = '加载失败：${e.runtimeType}';
    } finally {
      isLoading = false;
      _notify();
    }
  }

  Future<void> _readFreeSpace() async {
    freeSpace = await FreeSpace.read();
    _notify();
  }

  void stopLoading() => _stopRequested = true;

  /// Queues what is ticked and unticks it. Returns how many were queued.
  int save() {
    final added = BulkSaver.add([
      // Oldest first, so the gallery ends up with the newest on top.
      for (final item in items.reversed)
        if (isPicked(item)) jobFor(item),
    ]);
    pickNone();
    return added;
  }

  void _notify() {
    if (!_isDisposed) notifyListeners();
  }

  @override
  void dispose() {
    _isDisposed = true;
    _sub.cancel();
    super.dispose();
  }
}

class PhotoPickController extends BulkPickController<PhotoItem> {
  PhotoPickController({required super.mid, required super.userName});

  String? _offset;

  @override
  Duration get pause => const Duration(milliseconds: 1000);

  @override
  String keyOf(PhotoItem item) => photoKey(item.url);

  @override
  bool isSaved(PhotoItem item) => SavedRecord.isPhotoSaved(item.url);

  @override
  SaveJob jobFor(PhotoItem item) => PhotoJob(
    mid: mid,
    userName: userName,
    url: item.url,
    postId: item.postId,
    index: item.index,
    date: item.date,
  );

  @override
  Future<({List<PhotoItem> items, bool hasMore})> fetchPage() async {
    final res = await MemberHttp.memberDynamic(
      offset: _offset,
      mid: mid,
      unfiltered: true,
    );
    if (res case Success(:final response)) {
      final next = response.offset;
      final hasMore =
          response.hasMore == true &&
          next != null &&
          next.isNotEmpty &&
          next != _offset;
      _offset = next;
      return (items: photosIn(response.items, mid: mid), hasMore: hasMore);
    }
    throw SaveException('$res');
  }
}

class VideoPickController extends BulkPickController<SpaceArchiveItem> {
  VideoPickController({required super.mid, required super.userName});

  String? _lastAid;

  static const defaultQuality = 116;

  int get quality => SavedRecord.quality ?? defaultQuality;
  set quality(int value) {
    SavedRecord.quality = value;
    _notify();
  }

  @override
  Duration get pause => const Duration(milliseconds: 600);

  @override
  String keyOf(SpaceArchiveItem item) => item.bvid ?? 'av${item.param}';

  @override
  bool canPick(SpaceArchiveItem item) =>
      item.bvid != null && item.isPgc != true && item.isPugv != true;

  @override
  bool isSaved(SpaceArchiveItem item) =>
      item.bvid != null &&
      SavedRecord.isVideoSaved(item.bvid!, firstCid: item.cid);

  @override
  SaveJob jobFor(SpaceArchiveItem item) => VideoJob(
    mid: mid,
    userName: userName,
    title: item.title,
    cover: item.cover,
    bvid: item.bvid!,
    quality: quality,
  );

  @override
  Future<({List<SpaceArchiveItem> items, bool hasMore})> fetchPage() async {
    final res = await MemberHttp.spaceArchive(
      type: .video,
      mid: mid,
      aid: _lastAid,
      order: .pubdate,
    );
    if (res case Success(:final response)) {
      total = response.count ?? total;
      final page = response.item ?? const <SpaceArchiveItem>[];
      final last = page.lastOrNull?.param;
      final hasMore =
          response.hasNext != false && last != null && last != _lastAid;
      _lastAid = last ?? _lastAid;
      return (items: page, hasMore: hasMore);
    }
    throw SaveException('$res');
  }
}
