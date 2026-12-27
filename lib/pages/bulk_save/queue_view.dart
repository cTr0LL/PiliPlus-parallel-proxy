import 'package:PiliPlus/common/widgets/dialog/dialog.dart';
import 'package:PiliPlus/common/widgets/image/network_img_layer.dart';
import 'package:PiliPlus/plugin/bulk_save/save_names.dart';
import 'package:PiliPlus/services/bulk_save/bulk_saver.dart';
import 'package:PiliPlus/services/bulk_save/save_job.dart';
import 'package:PiliPlus/services/bulk_save/save_service.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

class SaveQueuePage extends StatelessWidget {
  const SaveQueuePage({super.key});

  // What needs attention comes first.
  static const _order = [
    SaveStatus.running,
    SaveStatus.failed,
    SaveStatus.waiting,
    SaveStatus.done,
  ];

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final groups = {for (final status in _order) status: <SaveJob>[]};
      for (final job in BulkSaver.jobs) {
        groups[job.status.value]!.add(job);
      }
      final jobs = [for (final group in groups.values) ...group];
      final failed = groups[SaveStatus.failed]!.length;
      final done = groups[SaveStatus.done]!.length;
      final unfinished = jobs.length - failed - done;
      return Scaffold(
        appBar: AppBar(
          title: const Text('保存队列'),
          actions: [
            if (failed > 0)
              const IconButton(
                tooltip: '重试失败的',
                onPressed: BulkSaver.retryFailed,
                icon: Icon(Icons.refresh),
              ),
            if (done + failed > 0)
              const IconButton(
                tooltip: '清除已结束的',
                onPressed: BulkSaver.clearFinished,
                icon: Icon(Icons.playlist_remove),
              ),
            if (unfinished > 0)
              IconButton(
                tooltip: '全部取消',
                onPressed: () => showConfirmDialog(
                  context: context,
                  title: Text('取消剩余的 $unfinished 项？'),
                  content: const Text('已经保存到相册的不受影响。'),
                  onConfirm: BulkSaver.cancelUnfinished,
                ),
                icon: const Icon(Icons.close),
              ),
            const SizedBox(width: 6),
          ],
        ),
        body: SafeArea(
          top: false,
          child: jobs.isEmpty
              ? const Center(child: Text('队列是空的'))
              : Column(
                  children: [
                    _Header(
                      done: done,
                      failed: failed,
                      total: jobs.length,
                      isActive: unfinished > 0,
                    ),
                    Expanded(
                      child: ListView.builder(
                        itemCount: jobs.length,
                        itemExtent: 72,
                        itemBuilder: (context, index) =>
                            _JobTile(jobs[index], key: ObjectKey(jobs[index])),
                      ),
                    ),
                  ],
                ),
        ),
      );
    });
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.done,
    required this.failed,
    required this.total,
    required this.isActive,
  });

  final int done;
  final int failed;
  final int total;
  final bool isActive;

  @override
  Widget build(BuildContext context) {
    final colorScheme = ColorScheme.of(context);
    return Obx(() {
      final reason = BulkSaver.pauseReason.value;
      final hint = SaveService.isRunning.value
          ? '可以切换到其他应用或锁屏，进度见通知栏'
          : '保存期间请让应用留在前台';
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 8, 8),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '已保存 $done / $total${failed > 0 ? '，失败 $failed' : ''}',
                  ),
                  if (isActive)
                    Text(
                      reason == null ? hint : '已暂停：$reason',
                      style: TextStyle(
                        fontSize: 12,
                        color: reason == null
                            ? colorScheme.outline
                            : colorScheme.error,
                      ),
                    ),
                ],
              ),
            ),
            if (reason != null && isActive)
              const TextButton(
                onPressed: BulkSaver.resume,
                child: Text('继续'),
              ),
          ],
        ),
      );
    });
  }
}

class _JobTile extends StatelessWidget {
  const _JobTile(this.job, {super.key});

  final SaveJob job;

  @override
  Widget build(BuildContext context) {
    final colorScheme = ColorScheme.of(context);
    final job = this.job;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 4, 6),
      child: Row(
        spacing: 12,
        children: [
          NetworkImgLayer(
            src: job is PhotoJob
                ? '${originalPhotoUrl(job.url)}@200w_200h_1c'
                : job.cover,
            width: job is PhotoJob ? 56 : 90,
            height: 56,
          ),
          Expanded(
            child: Obx(() {
              final status = job.status.value;
              final note = switch (status) {
                SaveStatus.waiting => '等待中',
                SaveStatus.running || SaveStatus.failed => job.note.value,
                SaveStatus.done => '已保存',
              };
              final percent = job.progress.value;
              return Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 4,
                children: [
                  Text(
                    job.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    status == SaveStatus.running && percent > 0
                        ? '$note ${(percent * 100).toStringAsFixed(0)}%'
                        : note,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: status == SaveStatus.failed
                          ? colorScheme.error
                          : colorScheme.outline,
                    ),
                  ),
                  if (status == SaveStatus.running)
                    LinearProgressIndicator(
                      value: percent > 0 ? percent : null,
                      minHeight: 3,
                    ),
                ],
              );
            }),
          ),
          IconButton(
            tooltip: '移除',
            onPressed: () => BulkSaver.cancel(job),
            icon: Icon(Icons.close, size: 18, color: colorScheme.outline),
          ),
        ],
      ),
    );
  }
}
