import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:PiliPlus/plugin/bulk_save/file_fetcher.dart';
import 'package:PiliPlus/plugin/bulk_save/save_names.dart';
import 'package:PiliPlus/plugin/bulk_save/saved_record.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

void main() {
  late Directory dir;
  setUpAll(() async {
    dir = Directory.systemTemp.createTempSync('bulk_save_');
    Hive.init(dir.path);
    await SavedRecord.open();
  });
  tearDownAll(() async {
    await Hive.close();
    dir.deleteSync(recursive: true);
  });

  group('names', () {
    test('match the ones BiliDownloadConverter gives', () {
      expect(
        userFolderName('喵姐咪咪', 3494352605153351),
        '喵姐咪咪 [3494352605153351]',
      );
      expect(
        videoFileName(title: '伊莱格泳装', bvid: 'BV1Lnnj6xEFE'),
        '伊莱格泳装 [BV1Lnnj6xEFE].mp4',
      );
      expect(
        videoFileName(
          title: 'Title',
          bvid: 'BV1Lnnj6xEFE', //
          part: 2,
          partCount: 3,
          partTitle: 'Part name',
        ),
        'Title - P2 Part name [BV1Lnnj6xEFE].mp4',
      );
    });

    test('replace characters that are not allowed', () {
      expect(safeName('a/b: "c"?', maxBytes: 99), 'a／b： ＂c＂？');
      expect(safeName('one\ntwo\t three', maxBytes: 99), 'one two three');
      expect(safeName('con', maxBytes: 99), '_con');
    });

    test('never start with a dot, which would hide them', () {
      expect(safeName('...hidden. ', maxBytes: 99), 'hidden');
      expect(safeName('...', maxBytes: 99, fallback: 'x'), 'x');
    });

    test('fit Android\'s 255 bytes, even with room for " (1)"', () {
      final long = '标题😀' * 60;
      for (final name in [
        videoFileName(title: long, bvid: 'BV1Lnnj6xEFE'),
        videoFileName(
          title: long,
          bvid: 'BV1Lnnj6xEFE', //
          part: 123,
          partCount: 200,
          partTitle: '分$long',
        ),
        photoFileName(
          userName: long,
          postId: '1' * 20,
          index: 99, //
          extension: 'jpeg',
          date: DateTime(2026),
        ),
        userFolderName(long, 3494352605153351),
      ]) {
        final bytes = utf8.encode(name);
        expect(bytes.length, lessThanOrEqualTo(251), reason: name);
        expect(name, isNot(contains('\uFFFD')));
      }
    });

    test('say whose picture it is', () {
      expect(
        photoFileName(
          userName: '喵姐咪咪',
          postId: '1012',
          index: 0, //
          extension: 'jpg',
          date: DateTime(2026, 1, 5),
        ),
        '喵姐咪咪 2026-01-05 [1012] 01.jpg',
      );
    });

    test('find the uploader in a picture url', () {
      const hash = '0123456789abcdef0123456789abcdef';
      const url = 'https://i0.hdslib.com/bfs/new_dyn/${hash}3494352605.jpg';
      expect(photoOwner(url), 3494352605);
      expect(photoOwner('$url@400w_30q.webp'), 3494352605);
      expect(photoOwner('https://i0.hdslib.com/bfs/archive/$hash.jpg'), isNull);
      expect(photoOwner('https://i0.hdslib.com/bfs/new_dyn/$hash.jpg'), isNull);
      expect(photoKey('$url@400w_30q.webp'), '${hash}3494352605');
      expect(photoExtension('$url@400w_30q.webp'), 'jpg');
      expect(originalPhotoUrl('$url@400w_30q.webp'), url);
    });
  });

  test('free space is read from df', () {
    expect(
      parseFreeSpace(
        'Filesystem     1K-blocks      Used Available Use% Mounted on\n'
        '/dev/block/dm-56 502000000 489000000 12582912  98% /data/user/0\n',
      ),
      12 << 30,
    );
    expect(parseFreeSpace(''), isNull);
    expect(parseFreeSpace('df: /x: Permission denied\n'), isNull);
  });

  group('record', () {
    test('a video counts as saved only once every part is', () async {
      await SavedRecord.addVideoPart('BVa', cid: 1, cids: [1, 2], quality: 80);
      expect(SavedRecord.isVideoSaved('BVa', firstCid: 1), isFalse);
      await SavedRecord.addVideoPart('BVa', cid: 2, cids: [1, 2], quality: 80);
      expect(SavedRecord.isVideoSaved('BVa', firstCid: 1), isTrue);
      expect(SavedRecord.isVideoSaved('BVother'), isFalse);
    });

    test('a replaced video counts as new', () async {
      await SavedRecord.addVideoPart('BVb', cid: 5, cids: [5], quality: 80);
      expect(SavedRecord.isVideoSaved('BVb', firstCid: 6), isFalse);
      await SavedRecord.addVideoPart('BVb', cid: 6, cids: [6], quality: 80);
      expect(SavedRecord.video('BVb')!.cids, [6]);
    });

    test('a picture is recognised at any size', () async {
      const url = 'https://i0.hdslib.com/bfs/new_dyn/abc1.jpg';
      expect(SavedRecord.isPhotoSaved(url), isFalse);
      await SavedRecord.addPhoto('$url@200w.webp');
      expect(SavedRecord.isPhotoSaved(url), isTrue);
    });

    test('a renamed user keeps the first folder', () {
      expect(SavedRecord.folderFor(7, '旧名'), '旧名 [7]');
      expect(SavedRecord.folderFor(7, '新名'), '旧名 [7]');
    });

    test('survives export and import, without losing newer entries', () async {
      final backup = jsonDecode(jsonEncode(SavedRecord.toJson()));
      await SavedRecord.addVideoPart('BVnew', cid: 9, cids: [9], quality: 64);
      await Hive.box<dynamic>('bulkSave').delete('v:BVa');
      expect(SavedRecord.isVideoSaved('BVa'), isFalse);

      await SavedRecord.importJson(backup as Map<String, dynamic>);
      expect(SavedRecord.isVideoSaved('BVa', firstCid: 1), isTrue);
      expect(SavedRecord.isVideoSaved('BVnew', firstCid: 9), isTrue);
      await expectLater(
        SavedRecord.importJson({'setting': 1}),
        throwsFormatException,
      );
    });
  });

  group('fetchToFile', () {
    final body = Uint8List.fromList(List.generate(300000, (i) => i * 7 & 0xFF));
    late HttpServer server;
    late HttpClient client;
    late File file;
    late String url;
    var requests = <String?>[];

    // Sends [body] from the requested offset, hanging up after [cutAfter].
    Future<void> serve(
      HttpRequest r, {
      int? cutAfter,
      bool ranges = true,
    }) async {
      final range = r.headers.value('range');
      final from = !ranges || range == null
          ? 0
          : int.parse(range.substring(6, range.length - 1));
      final part = Uint8List.sublistView(body, from);
      r.response.contentLength = part.length;
      if (from > 0) {
        r.response.statusCode = 206;
        r.response.headers.set(
          'content-range',
          'bytes $from-${body.length - 1}/${body.length}', //
        );
      }
      if (cutAfter == null || cutAfter >= part.length) {
        r.response.add(part);
        await r.response.close();
      } else {
        final socket = await r.response.detachSocket();
        socket.add(Uint8List.sublistView(part, 0, cutAfter));
        await socket.flush();
        await socket.close();
      }
    }

    Future<int> fetch(
      void Function(HttpRequest r) handler, {
      bool Function()? isCancelled,
    }) {
      server.listen((r) {
        requests.add(r.headers.value('range'));
        handler(r);
      });
      return fetchToFile(
        client: client,
        url: url,
        file: file,
        isCancelled: isCancelled, //
        backoff: const Duration(milliseconds: 5),
        maxAttempts: 3,
      );
    }

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      client = HttpClient();
      url = 'http://127.0.0.1:${server.port}/x';
      file = File('${dir.path}/out');
      requests = [];
    });
    tearDown(() async {
      client.close(force: true);
      await server.close(force: true);
    });

    test('continues after dropped connections', () async {
      final size = await fetch((r) => serve(r, cutAfter: 100000));
      expect(size, body.length);
      expect(file.readAsBytesSync(), body);
      expect(requests.length, greaterThan(1));
      expect(requests.last, startsWith('bytes='));
    });

    test('starts over cleanly if the server ignores ranges', () async {
      var first = true;
      final size = await fetch((r) {
        serve(r, cutAfter: first ? 100000 : null, ranges: false);
        first = false;
      });
      expect(size, body.length);
      expect(file.readAsBytesSync(), body);
    });

    test('gives up when it can never get further', () async {
      await expectLater(
        fetch((r) => serve(r, cutAfter: 100000, ranges: false)),
        throwsA(isA<HttpException>()),
      );
      expect(requests.length, 3);
    });

    test('gives up at once when refused', () async {
      await expectLater(
        fetch((r) => (r.response..statusCode = 403).close()),
        throwsA(isA<HttpException>()),
      );
      expect(requests.length, 1);
    });

    test('retries server errors, but not forever', () async {
      await expectLater(
        fetch((r) => (r.response..statusCode = 503).close()),
        throwsA(isA<HttpException>()),
      );
      expect(requests.length, 3);
    });

    test('stops when cancelled', () async {
      var polls = 0;
      await expectLater(
        fetch(serve, isCancelled: () => ++polls > 1),
        throwsA(isA<SaveCancelled>()),
      );
    });
  });
}
