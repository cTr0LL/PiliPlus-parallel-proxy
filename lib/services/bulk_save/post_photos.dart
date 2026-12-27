import 'package:PiliPlus/models/dynamics/result.dart';

typedef PhotoItem = ({String url, String postId, int index, DateTime? date});

/// The pictures user [mid] put in [posts]. Leaves out what they only reposted.
List<PhotoItem> photosIn(List<DynamicItemModel>? posts, {required int mid}) {
  final photos = <PhotoItem>[];
  for (final post in posts ?? const <DynamicItemModel>[]) {
    // A repost keeps the other user's post, pictures included, in `orig`.
    final author = post.modules.moduleAuthor;
    if (author?.mid != null && author!.mid != mid) continue;
    final seconds = author?.pubTs;
    final date = seconds == null
        ? null
        : DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
    final pics =
        post.modules.moduleDynamic?.major?.opus?.pics ?? const <OpusPicModel>[];
    for (final (index, pic) in pics.indexed) {
      final url = pic.url ?? pic.src;
      if (url == null || url.isEmpty) continue;
      photos.add((url: url, postId: '${post.idStr}', index: index, date: date));
    }
  }
  return photos;
}
