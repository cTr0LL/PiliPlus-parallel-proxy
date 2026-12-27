import 'package:PiliPlus/common/style.dart';
import 'package:PiliPlus/common/widgets/badge.dart';
import 'package:PiliPlus/common/widgets/image/network_img_layer.dart';
import 'package:PiliPlus/models/common/badge_type.dart';
import 'package:PiliPlus/models_new/space/space_archive/item.dart';
import 'package:PiliPlus/pages/bulk_save/controller.dart';
import 'package:PiliPlus/pages/bulk_save/widgets.dart';
import 'package:PiliPlus/plugin/bulk_save/saved_record.dart';
import 'package:PiliPlus/utils/date_utils.dart';
import 'package:PiliPlus/utils/duration_utils.dart';
import 'package:PiliPlus/utils/grid.dart';
import 'package:PiliPlus/utils/page_utils.dart';
import 'package:material_ui/material_ui.dart'
    hide SliverGridDelegateWithMaxCrossAxisExtent;

/// Every video a user has uploaded, to pick from and save.
class BulkSaveVideosPage extends StatefulWidget {
  const BulkSaveVideosPage({super.key, required this.mid, this.userName});

  final int mid;
  final String? userName;

  @override
  State<BulkSaveVideosPage> createState() => _BulkSaveVideosPageState();
}

class _BulkSaveVideosPageState extends State<BulkSaveVideosPage>
    with GridMixin {
  late final _controller = VideoPickController(
    mid: widget.mid,
    userName: widget.userName,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return BulkPickScaffold(
      controller: _controller,
      title: '批量保存视频',
      unit: '个',
      option: (context) => QualityPicker(
        value: _controller.quality,
        onChanged: (value) => _controller.quality = value,
      ),
      sliver: (context) => SliverGrid.builder(
        gridDelegate: gridDelegate,
        itemCount: _controller.items.length,
        itemBuilder: (context, index) =>
            _tile(context, _controller.items[index]),
      ),
    );
  }

  void _open(SpaceArchiveItem item) {
    if (item.bvid == null || item.cid == null) return;
    PageUtils.toVideoPage(
      bvid: item.bvid,
      cid: item.cid!,
      cover: item.cover,
      title: item.title,
    );
  }

  /// When it was saved, or why it cannot be.
  String? _remark(SpaceArchiveItem item) {
    if (!_controller.canPick(item)) return '番剧或课程，不支持保存';
    final saved = SavedRecord.video(item.bvid!);
    if (saved == null) return null;
    final day = DateFormatUtils.longFormat.format(saved.time);
    if (_controller.isSaved(item)) return '已保存 $day';
    return saved.cids.length < saved.parts
        ? '已保存 ${saved.cids.length}/${saved.parts} 个分P'
        : '保存过旧版本 $day';
  }

  Widget _tile(BuildContext context, SpaceArchiveItem item) {
    final colorScheme = ColorScheme.of(context);
    final isPicked = _controller.isPicked(item);
    final remark = _remark(item);
    final small = TextStyle(fontSize: 12, color: colorScheme.outline);
    return InkWell(
      onTap: () => _controller.toggle(item),
      onLongPress: () => _open(item),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: Style.safeSpace,
          vertical: 5,
        ),
        child: Row(
          spacing: 10,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                Opacity(
                  opacity: isPicked ? 1 : 0.45,
                  child: NetworkImgLayer(
                    src: item.cover,
                    width: 160,
                    height: 100,
                  ),
                ),
                if (_controller.canPick(item))
                  Positioned(
                    top: 5,
                    left: 5,
                    child: PickMark(isPicked: isPicked),
                  ),
                if (item.badges?.isNotEmpty ?? false)
                  PBadge(
                    text: item.badges!.map((e) => e.text).join('|'),
                    right: 6,
                    top: 6,
                  ),
                if (item.duration > 0)
                  PBadge(
                    text: DurationUtils.formatDuration(item.duration),
                    right: 6,
                    bottom: 6,
                    type: PBadgeType.gray,
                  ),
              ],
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      item.title,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(height: 1.4),
                    ),
                  ),
                  if (remark != null)
                    Text(
                      remark,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: small.copyWith(color: colorScheme.primary),
                    ),
                  Text(item.publishTimeText ?? '', maxLines: 1, style: small),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
