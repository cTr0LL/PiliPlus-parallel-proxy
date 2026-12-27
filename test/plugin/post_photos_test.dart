import 'dart:io';

import 'package:PiliPlus/models/dynamics/result.dart';
import 'package:PiliPlus/services/bulk_save/post_photos.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

Map<String, dynamic> _post(
  String id,
  int mid, {
  List<String>? pictures,
  Map<String, dynamic>? orig,
}) => {
  'id_str': id,
  'type': 'DYNAMIC_TYPE_DRAW',
  'visible': true,
  'modules': {
    'module_author': {'mid': mid, 'name': 'name', 'pub_ts': 1767225600},
    'module_dynamic': {
      'major': pictures == null
          ? null
          : {
              'type': 'MAJOR_TYPE_OPUS',
              'opus': {
                'pics': [
                  for (final url in pictures)
                    {'url': url, 'width': 100, 'height': 200, 'size': 12.5},
                ],
              },
            },
    },
  },
  'orig': ?orig,
};

void main() {
  // Reading a post looks at the app's settings.
  late Directory dir;
  setUpAll(() async {
    dir = Directory.systemTemp.createTempSync('post_photos_');
    Hive.init(dir.path);
    GStorage.setting = await Hive.openBox('setting');
  });
  tearDownAll(() async {
    await Hive.close();
    dir.deleteSync(recursive: true);
  });

  List<PhotoItem> photos(List<Map<String, dynamic>> items) => photosIn(
    DynamicsDataModel.fromJson({
      'has_more': false,
      'offset': '',
      'items': items,
    }, unfiltered: true).items,
    mid: 7,
  );

  test('lists every picture of every post, in order', () {
    final found = photos([
      _post('11', 7, pictures: ['a.jpg', 'b.png']),
      _post('12', 7, pictures: ['c.jpg']),
    ]);
    expect(
      [for (final p in found) (p.postId, p.index, p.url)],
      [('11', 0, 'a.jpg'), ('11', 1, 'b.png'), ('12', 0, 'c.jpg')],
    );
    expect(found.first.date!.toUtc(), DateTime.utc(2026));
  });

  test('skips posts without pictures, and reposted ones', () {
    expect(
      photos([
        _post('21', 7),
        _post('22', 7, orig: _post('3', 9, pictures: ['theirs.jpg'])),
        _post('23', 9, pictures: ['theirs.jpg']),
      ]),
      isEmpty,
    );
  });

  test('copes with an empty page', () {
    expect(photosIn(null, mid: 7), isEmpty);
    expect(photos([]), isEmpty);
  });
}
