import 'package:PiliPlus/models_new/video/video_detail/data.dart';
import 'package:PiliPlus/pages/bulk_save/controller.dart';
import 'package:PiliPlus/pages/bulk_save/widgets.dart';
import 'package:PiliPlus/plugin/bulk_save/saved_record.dart';
import 'package:PiliPlus/services/bulk_save/bulk_saver.dart';
import 'package:PiliPlus/services/bulk_save/save_job.dart';
import 'package:PiliPlus/utils/date_utils.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

/// Saves the video being watched to the gallery as one MP4.
Future<void> showSaveVideoDialog(
  BuildContext context, {
  required VideoDetailData detail,
  required String bvid,
  required int cid,
}) async {
  final owner = detail.owner;
  if (owner?.mid == null) {
    SmartDialog.showToast('视频信息还没有加载完成');
    return;
  }
  try {
    await SavedRecord.open();
  } catch (_) {
    SmartDialog.showToast('无法读取保存记录');
    return;
  }
  if (!context.mounted) return;

  final parts = detail.pages?.length ?? 1;
  final saved = SavedRecord.video(bvid);
  var quality = SavedRecord.quality ?? VideoPickController.defaultQuality;
  var onlyThisPart = true;

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        final colorScheme = ColorScheme.of(context);
        final isSaved =
            saved != null &&
            (parts > 1 && onlyThisPart
                ? saved.cids.contains(cid)
                : SavedRecord.isVideoSaved(bvid, firstCid: cid));
        return AlertDialog(
          title: const Text('保存到相册'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                detail.title ?? bvid,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              if (isSaved)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    '${DateFormatUtils.longFormat.format(saved.time)} 已经保存过',
                    style: TextStyle(color: colorScheme.error),
                  ),
                ),
              const SizedBox(height: 8),
              QualityPicker(
                value: quality,
                onChanged: (value) => setState(() => quality = value),
              ),
              if (parts > 1)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: onlyThisPart,
                  onChanged: (value) => setState(() => onlyThisPart = value!),
                  title: Text('只保存当前分P（共 $parts 个）'),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: Get.back,
              child: Text('取消', style: TextStyle(color: colorScheme.outline)),
            ),
            TextButton(
              onPressed: () => Get.back(result: true),
              child: Text(isSaved ? '再次保存' : '保存'),
            ),
          ],
        );
      },
    ),
  );
  if (confirmed != true) return;

  SavedRecord.quality = quality;
  final added = BulkSaver.add([
    VideoJob(
      mid: owner!.mid!,
      userName: owner.name ?? '',
      title: detail.title ?? bvid,
      cover: detail.pic,
      bvid: bvid,
      quality: quality,
      onlyCid: parts > 1 && onlyThisPart ? cid : null,
    ),
  ]);
  SmartDialog.showToast(added > 0 ? '已开始保存，进度见「离线缓存」页右上角' : '已经在保存队列中');
}
