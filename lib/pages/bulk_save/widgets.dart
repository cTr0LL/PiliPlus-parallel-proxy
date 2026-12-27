import 'package:PiliPlus/common/widgets/loading_widget/http_error.dart';
import 'package:PiliPlus/common/widgets/loading_widget/loading_widget.dart';
import 'package:PiliPlus/models/common/video/base_quality.dart';
import 'package:PiliPlus/pages/bulk_save/controller.dart';
import 'package:PiliPlus/pages/bulk_save/queue_view.dart';
import 'package:PiliPlus/services/bulk_save/bulk_saver.dart';
import 'package:PiliPlus/services/bulk_save/free_space.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

/// The frame shared by the photo and the video picker.
class BulkPickScaffold extends StatelessWidget {
  const BulkPickScaffold({
    super.key,
    required this.controller,
    required this.title,
    required this.unit,
    required this.sliver,
    this.option,
  });

  final BulkPickController<Object?> controller;
  final String title;

  /// Counting word, e.g. 张.
  final String unit;
  final WidgetBuilder sliver;

  /// Shown at the left of the bottom bar.
  final WidgetBuilder? option;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => Scaffold(
        appBar: AppBar(
          title: Text(title),
          actions: [
            IconButton(
              tooltip: controller.pickedCount > 0 ? '全不选' : '全选未保存的',
              onPressed: controller.pickedCount > 0
                  ? controller.pickNone
                  : controller.pickUnsaved,
              icon: Icon(
                controller.pickedCount > 0 ? Icons.deselect : Icons.select_all,
              ),
            ),
            const SaveQueueButton(),
            const SizedBox(width: 6),
          ],
        ),
        body: _body(context),
        bottomNavigationBar: _bottomBar(context),
      ),
    );
  }

  Widget _body(BuildContext context) {
    if (controller.items.isEmpty) {
      if (controller.isLoading) return m3eLoading;
      return CustomScrollView(
        slivers: [
          HttpError(
            errMsg: controller.error ?? '没有可保存的内容',
            onReload: controller.isEnd ? null : controller.load,
          ),
        ],
      );
    }
    return SafeArea(
      top: false,
      bottom: false,
      child: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(child: _status(context)),
          sliver(context),
          const SliverToBoxAdapter(child: SizedBox(height: 24)),
        ],
      ),
    );
  }

  Widget _status(BuildContext context) {
    final colorScheme = ColorScheme.of(context);
    final total = controller.total;
    final count = total == null || controller.isEnd
        ? '${controller.items.length} $unit'
        : '${controller.items.length} / $total $unit';
    final (text, action, onTap) = switch (controller) {
      _ when controller.isLoading => (
        '正在加载，已有 $count',
        '停止',
        controller.stopLoading,
      ),
      BulkPickController(:final error?) => (
        '已加载 $count，$error',
        '重试',
        controller.load,
      ),
      _ when controller.isEnd => ('共 $count', null, null),
      _ => ('已加载 $count', '继续加载', controller.load),
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 4, 0),
      child: SizedBox(
        height: 40,
        child: Row(
          children: [
            Expanded(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: colorScheme.outline),
              ),
            ),
            if (action != null)
              TextButton(onPressed: onTap, child: Text(action)),
          ],
        ),
      ),
    );
  }

  Widget _bottomBar(BuildContext context) {
    final picked = controller.pickedCount;
    return Material(
      color: ColorScheme.of(context).surfaceContainer,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (controller.items.isNotEmpty) ?option?.call(context),
                    if (controller.freeSpace case final free?)
                      Padding(
                        padding: const EdgeInsets.only(left: 4),
                        child: Text(
                          '手机剩余 ${FreeSpace.format(free)}',
                          style: TextStyle(
                            fontSize: 12,
                            color: ColorScheme.of(context).outline,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              FilledButton(
                onPressed: picked == 0
                    ? null
                    : () {
                        final added = controller.save();
                        if (added == 0) SmartDialog.showToast('已经在保存队列中');
                        Get.to(const SaveQueuePage());
                      },
                child: Text(picked == 0 ? '保存' : '保存 $picked $unit'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Opens the queue; shows how much is left in it.
class SaveQueueButton extends StatelessWidget {
  const SaveQueueButton({super.key});

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final left = BulkSaver.jobs.where(BulkSaver.isUnfinished).length;
      return IconButton(
        tooltip: '保存队列',
        onPressed: () => Get.to(const SaveQueuePage()),
        icon: Badge(
          isLabelVisible: left > 0,
          label: Text('$left'),
          child: const Icon(Icons.save_alt),
        ),
      );
    });
  }
}

class QualityPicker extends StatelessWidget {
  const QualityPicker({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final int value;
  final ValueChanged<int> onChanged;

  static const _choices = [
    VideoQuality.super8k,
    VideoQuality.super4K,
    VideoQuality.high108060,
    VideoQuality.high1080,
    VideoQuality.high720,
    VideoQuality.clear480,
  ];

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<int>(
      tooltip: '最高画质',
      initialValue: value,
      onSelected: onChanged,
      itemBuilder: (context) => [
        for (final quality in _choices)
          PopupMenuItem(value: quality.code, child: Text(quality.desc)),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('最高画质：${VideoQuality.fromCode(value).shortDesc}'),
            const Icon(Icons.arrow_drop_down),
          ],
        ),
      ),
    );
  }
}

class PickMark extends StatelessWidget {
  const PickMark({super.key, required this.isPicked});

  final bool isPicked;

  @override
  Widget build(BuildContext context) {
    final colorScheme = ColorScheme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: isPicked ? colorScheme.primary : Colors.black38,
        border: Border.all(color: Colors.white, width: 1.5),
      ),
      child: SizedBox.square(
        dimension: 22,
        child: isPicked
            ? Icon(Icons.check, size: 16, color: colorScheme.onPrimary)
            : null,
      ),
    );
  }
}
