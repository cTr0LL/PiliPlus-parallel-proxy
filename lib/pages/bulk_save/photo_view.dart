import 'package:PiliPlus/common/widgets/badge.dart';
import 'package:PiliPlus/common/widgets/image/network_img_layer.dart';
import 'package:PiliPlus/models/common/badge_type.dart';
import 'package:PiliPlus/models/common/image_preview_type.dart';
import 'package:PiliPlus/pages/bulk_save/controller.dart';
import 'package:PiliPlus/pages/bulk_save/widgets.dart';
import 'package:PiliPlus/plugin/bulk_save/save_names.dart';
import 'package:PiliPlus/utils/page_utils.dart';
import 'package:material_ui/material_ui.dart';

/// Every picture in a user's own posts, to pick from and save.
class BulkSavePhotosPage extends StatefulWidget {
  const BulkSavePhotosPage({super.key, required this.mid, this.userName});

  final int mid;
  final String? userName;

  @override
  State<BulkSavePhotosPage> createState() => _BulkSavePhotosPageState();
}

class _BulkSavePhotosPageState extends State<BulkSavePhotosPage> {
  late final _controller = PhotoPickController(
    mid: widget.mid,
    userName: widget.userName,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _view(int index) => PageUtils.imageView(
    initialPage: index,
    imgList: [
      for (final item in _controller.items)
        SourceModel(url: originalPhotoUrl(item.url)),
    ],
    tag: 'bulkSave',
  );

  @override
  Widget build(BuildContext context) {
    return BulkPickScaffold(
      controller: _controller,
      title: '批量保存图片',
      unit: '张',
      sliver: (context) => SliverGrid.builder(
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 140,
          mainAxisSpacing: 3,
          crossAxisSpacing: 3,
        ),
        itemCount: _controller.items.length,
        itemBuilder: (context, index) => _tile(index),
      ),
    );
  }

  Widget _tile(int index) {
    final item = _controller.items[index];
    final isPicked = _controller.isPicked(item);
    return GestureDetector(
      onTap: () => _controller.toggle(item),
      onLongPress: () => _view(index),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Opacity(
            opacity: isPicked ? 1 : 0.45,
            child: LayoutBuilder(
              builder: (context, constraints) => NetworkImgLayer(
                src: '${originalPhotoUrl(item.url)}@360w_360h_1c',
                width: constraints.maxWidth,
                height: constraints.maxHeight,
                borderRadius: BorderRadius.zero,
                quality: 60,
              ),
            ),
          ),
          Positioned(top: 5, right: 5, child: PickMark(isPicked: isPicked)),
          if (_controller.isSaved(item))
            const PBadge(
              text: '已保存',
              top: 6,
              left: 6,
              type: PBadgeType.gray,
            ),
          Positioned(
            right: 0,
            bottom: 0,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _view(index),
              child: const Padding(
                padding: EdgeInsets.fromLTRB(12, 12, 5, 5),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.black38,
                  ),
                  child: Padding(
                    padding: EdgeInsets.all(3),
                    child: Icon(
                      Icons.zoom_out_map,
                      size: 16,
                      color: Colors.white,
                      semanticLabel: '查看大图',
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
