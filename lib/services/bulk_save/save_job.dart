import 'dart:io';
import 'dart:isolate';

import 'package:PiliPlus/common/constants.dart';
import 'package:PiliPlus/http/browser_ua.dart';
import 'package:PiliPlus/http/constants.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/video.dart';
import 'package:PiliPlus/models/common/account_type.dart';
import 'package:PiliPlus/models/common/video/video_type.dart';
import 'package:PiliPlus/models/video/play/url.dart';
import 'package:PiliPlus/models_new/video/video_detail/data.dart';
import 'package:PiliPlus/models_new/video/video_detail/page.dart';
import 'package:PiliPlus/plugin/bulk_save/file_fetcher.dart';
import 'package:PiliPlus/plugin/bulk_save/save_names.dart';
import 'package:PiliPlus/plugin/bulk_save/saved_record.dart';
import 'package:PiliPlus/plugin/mp4_joiner/mp4_joiner.dart';
import 'package:PiliPlus/plugin/parallel_proxy/proxy_service.dart';
import 'package:PiliPlus/services/bulk_save/free_space.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/extension/string_ext.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:PiliPlus/utils/video_utils.dart';
import 'package:get/get.dart';
import 'package:path/path.dart' as path;
import 'package:saver_gallery/saver_gallery.dart';

enum SaveStatus { waiting, running, done, failed }

class SaveException implements Exception {
  const SaveException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// This one item cannot be saved, whatever the network does. Unlike other
/// failures it says nothing about the rest of the queue.
class SaveUnavailable extends SaveException {
  const SaveUnavailable(super.message);
}

/// Going on would fill the phone up.
class SaveNoSpace extends SaveException {
  const SaveNoSpace(super.message);
}

/// One row of the save queue.
sealed class SaveJob {
  SaveJob({
    required this.mid,
    required this.userName,
    required this.title,
    required this.cover,
  });

  static const _headers = {
    HttpHeaders.refererHeader: HttpString.baseUrl,
    HttpHeaders.userAgentHeader: BrowserUa.pc,
  };

  /// The user whose folder this goes into.
  final int mid;
  final String userName;
  final String title;
  final String? cover;

  final status = SaveStatus.waiting.obs;
  final progress = 0.0.obs;

  /// What is happening, or what went wrong.
  final note = ''.obs;

  bool isCancelled = false;

  /// Two jobs with the same key would save the same thing.
  String get key;

  /// Downloads into [dir], an empty folder that is deleted afterwards, and
  /// moves the result into the gallery.
  Future<void> run(HttpClient client, Directory dir);

  void setProgress(double value) {
    // Every received block would otherwise rebuild the row.
    if ((value - progress.value).abs() >= 0.005) {
      progress.value = value.clamp(0.0, 1.0);
    }
  }

  void _checkCancelled() {
    if (isCancelled) throw const SaveCancelled();
  }

  /// [bytes] is what the finished file is expected to take. The gallery copies
  /// it before the original can be deleted, so twice that is needed.
  static Future<void> _requireSpace(int bytes) async {
    final free = await FreeSpace.read();
    if (free != null && free - bytes * 2 < FreeSpace.reserve) {
      throw SaveNoSpace('手机只剩 ${FreeSpace.format(free)}，空间不足');
    }
  }

  Future<void> _toGallery(
    File file,
    String name, {
    required String root,
  }) async {
    _checkCancelled();
    final folder = SavedRecord.folderFor(mid, userName);
    final result = await SaverGallery.saveFile(
      filePath: file.path,
      fileName: name,
      albumPath: '$root/${Constants.appName}/$folder',
      skipIfExists: false,
    );
    if (!result.isSuccess) {
      throw SaveException('写入相册失败：${result.errorMessage ?? '未知错误'}');
    }
  }
}

final class PhotoJob extends SaveJob {
  PhotoJob({
    required super.mid,
    required super.userName,
    required this.url,
    required this.postId,
    required this.index,
    this.date,
  }) : super(
         title: photoFileName(
           userName: userName,
           postId: postId,
           index: index,
           extension: photoExtension(url),
           date: date,
         ),
         cover: url,
       );

  final String url;
  final String postId;
  final int index;
  final DateTime? date;

  @override
  String get key => photoKey(url);

  @override
  Future<void> run(HttpClient client, Directory dir) async {
    note.value = '下载中';
    await SaveJob._requireSpace(0);
    // The gallery takes the file type from this name's extension.
    final file = File(path.join(dir.path, 'photo.${photoExtension(url)}'));
    await fetchToFile(
      client: client,
      url: originalPhotoUrl(url).http2https,
      file: file,
      headers: SaveJob._headers,
      onProgress: (received, total) {
        if (total != null && total > 0) setProgress(received / total);
      },
      isCancelled: () => isCancelled,
    );
    await _toGallery(file, title, root: 'Pictures');
    await SavedRecord.addPhoto(url);
  }
}

final class VideoJob extends SaveJob {
  VideoJob({
    required super.mid,
    required super.userName,
    required super.title,
    required super.cover,
    required this.bvid,
    required this.quality,
    this.onlyCid,
  });

  final String bvid;

  /// The best quality to take; lower if the video does not have it.
  final int quality;

  /// Save just this part of a video that has several.
  final int? onlyCid;

  final _finished = <int>{};
  bool? _again;

  @override
  String get key => onlyCid == null ? bvid : '$bvid/$onlyCid';

  @override
  Future<void> run(HttpClient client, Directory dir) async {
    note.value = '获取视频信息';
    final intro = await VideoHttp.videoIntro(bvid: bvid);
    final VideoDetailData detail;
    switch (intro) {
      case Success(:final response):
        detail = response;
      default:
        throw SaveException('获取视频信息失败：$intro');
    }
    if (detail.redirectUrl != null) {
      throw const SaveUnavailable('番剧或课程，不支持保存');
    }
    final all = [...?detail.pages?.where((e) => e.cid != null)];
    final wanted = [
      for (final (index, part) in all.indexed)
        if (onlyCid == null || part.cid == onlyCid) (index + 1, part),
    ];
    if (wanted.isEmpty) throw const SaveUnavailable('视频不存在或已失效');

    // Finish a video that was only partly saved. One already saved in full was
    // picked again on purpose, so that is saved once more from the start.
    final saved = {...?SavedRecord.video(bvid)?.cids};
    _again ??= wanted.every((e) => saved.contains(e.$2.cid));
    final todo = [
      for (final e in wanted)
        if (!_finished.contains(e.$2.cid) &&
            (_again! || !saved.contains(e.$2.cid)))
          e,
    ];

    for (final (done, (number, part)) in todo.indexed) {
      final prefix = todo.length > 1 ? '${done + 1}/${todo.length} ' : '';
      final got = await _savePart(
        client,
        dir,
        detail: detail,
        part: part,
        number: number,
        count: all.length,
        prefix: prefix,
        report: (value) => setProgress((done + value) / todo.length),
      );
      _finished.add(part.cid!);
      await SavedRecord.addVideoPart(
        bvid,
        cid: part.cid!,
        cids: [for (final e in all) e.cid!],
        quality: got,
      );
    }
  }

  /// Returns the quality that was saved.
  Future<int> _savePart(
    HttpClient client,
    Directory dir, {
    required VideoDetailData detail,
    required Part part,
    required int number,
    required int count,
    required String prefix,
    required void Function(double value) report,
  }) async {
    _checkCancelled();
    note.value = '$prefix获取下载地址';
    final res = await VideoHttp.videoUrl(
      bvid: bvid,
      cid: part.cid!,
      qn: quality,
      tryLook: !Accounts.get(AccountType.video).isLogin && Pref.p1080,
      videoType: VideoType.ugc,
    );
    final PlayUrlModel play;
    switch (res) {
      case Success(:final response):
        play = response;
      default:
        throw SaveException('获取下载地址失败：$res');
    }

    final output = File(path.join(dir.path, 'out.mp4'));
    final int got;
    if (play.dash case final dash? when dash.video?.isNotEmpty ?? false) {
      _requireWhole(dash.duration, part);
      final (code, _, _, video) = VideoUtils.findTargetVideo(
        dash.video!,
        quality,
        play.acceptQuality,
        play.supportFormats!,
        // Easiest to play elsewhere first.
        const [.AVC, .HEVC, .AV1],
      );
      got = code;
      final audio = dash.audio?.isNotEmpty ?? false
          ? VideoUtils.findTargetAudio(dash.audio!, Pref.defaultAudioQa)
          : null;

      final videoRate = video.bandWidth ?? 1;
      final audioRate = audio?.bandWidth ?? 0;
      final videoShare = videoRate / (videoRate + audioRate);
      await SaveJob._requireSpace(
        (videoRate + audioRate) ~/ 8 * (dash.duration ?? 0),
      );

      note.value = '$prefix下载中';
      final videoFile = File(path.join(dir.path, 'video.m4s'));
      await _fetch(
        client,
        video.playUrls,
        videoFile,
        (value) => report(value * videoShare),
      );
      final audioFile = File(path.join(dir.path, 'audio.m4s'));
      if (audio != null) {
        await _fetch(
          client,
          audio.playUrls,
          audioFile,
          (value) => report(videoShare + value * (1 - videoShare)),
          isAudio: true,
        );
      }

      _checkCancelled();
      note.value = '$prefix合并中';
      await _join(
        [videoFile.path, if (audio != null) audioFile.path],
        output.path,
        (
          title: count > 1 ? '${detail.title} - ${part.part}' : detail.title,
          artist: detail.owner?.name,
          comment: '${HttpString.baseUrl}/video/$bvid',
        ),
      );
      // Free the space before the gallery takes its own copy.
      await videoFile.delete();
      if (audio != null) await audioFile.delete();
    } else if (play.durl case [final only]
        when play.format?.contains('mp4') ?? false) {
      _requireWhole((only.length ?? 0) ~/ 1000, part);
      got = play.quality ?? 0;
      await SaveJob._requireSpace(only.size ?? 0);
      note.value = '$prefix下载中';
      await _fetch(client, only.playUrls, output, report);
    } else {
      throw const SaveUnavailable('该视频的格式不支持保存');
    }

    note.value = '$prefix保存到相册';
    await _toGallery(
      output,
      videoFileName(
        title: detail.title ?? title,
        bvid: bvid,
        part: number,
        partCount: count,
        partTitle: part.part,
      ),
      root: 'Movies',
    );
    await output.delete();
    return got;
  }

  /// Paid and members-only videos answer with a short preview instead of an
  /// error. Saving that would mark the video as saved when it is not.
  static void _requireWhole(int? seconds, Part part) {
    final expected = part.duration;
    if (seconds != null && expected != null && seconds + 10 < expected) {
      throw const SaveUnavailable('当前账号只能试看，未保存');
    }
  }

  Future<void> _fetch(
    HttpClient client,
    Iterable<String> urls,
    File file,
    void Function(double value) report, {
    bool isAudio = false,
  }) async {
    final direct = VideoUtils.getCdnUrl(urls, isAudio: isAudio);
    final url = ProxyService.lease(direct, urls, isAudio: isAudio);
    try {
      await fetchToFile(
        client: client,
        url: url,
        file: file,
        headers: SaveJob._headers,
        onProgress: (received, total) {
          if (total != null && total > 0) report(received / total);
        },
        isCancelled: () => isCancelled,
      );
    } finally {
      ProxyService.release(url);
    }
  }
}

// Top level, so that the isolate is sent these arguments and nothing else.
Future<void> _join(List<String> inputs, String outPath, Mp4Tags tags) =>
    Isolate.run(
      () => joinMp4Sync(inputs: inputs, outPath: outPath, tags: tags),
    );
