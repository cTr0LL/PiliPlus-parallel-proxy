// Checks lib/plugin/mp4_joiner against ffmpeg. Needs ffmpeg + ffprobe on PATH.
//
//   dart run tool/mp4_joiner/selftest.dart [folder of real downloads]
//
// Every packet of the joined file must match the source in content, size, order,
// keyframe flag and timestamp, and the whole file must decode without errors.
// A folder argument is searched for video.m4s / audio.m4s pairs.
import 'dart:convert' show utf8;
import 'dart:io';

import 'package:PiliPlus/plugin/mp4_joiner/mp4_joiner.dart';

int _passed = 0;
int _failed = 0;

void _check(String name, bool ok, [String? detail]) {
  ok ? _passed++ : _failed++;
  stdout.writeln('  ${ok ? 'PASS' : 'FAIL'}  $name');
  if (!ok && detail != null) stdout.writeln('        $detail');
}

Future<String> _run(String exe, List<String> args) async {
  final r = await Process.run(exe, args, stdoutEncoding: utf8);
  if (r.exitCode != 0) {
    throw Exception('$exe failed: ${(r.stderr as String).trim()}');
  }
  return r.stdout as String;
}

typedef _Packet = ({double pts, String rest});

Future<List<_Packet>> _packets(String file, String stream) async {
  final out = await _run('ffprobe', [
    '-v', 'error', '-select_streams', stream, //
    '-show_entries', 'packet=pts_time,size,flags,data_hash', //
    '-show_data_hash', 'md5', '-of', 'csv=p=0', file, //
  ]);
  return [
    for (final line in out.split('\n').map((l) => l.trim()))
      if (line.isNotEmpty)
        (
          pts: double.tryParse(line.split(',').first) ?? double.nan,
          // Packets with side data get an extra, empty, trailing column.
          rest: line
              .substring(line.indexOf(',') + 1)
              .replaceFirst(RegExp(r',+$'), ''),
        ),
  ];
}

Future<void> _verify(
  String name,
  String video,
  String? audio,
  String out, {
  bool large = false,
}) async {
  try {
    joinMp4Sync(
      inputs: [video, ?audio],
      outPath: out,
      forceLargeOffsets: large,
      tags: (title: '标题 $name', artist: 'UP主', comment: null),
    );
  } catch (e) {
    return _check('$name: joined', false, '$e');
  }

  for (final (stream, source) in [
    ('v:0', video),
    if (audio != null) ('a:0', audio),
  ]) {
    final (want, got) = await (
      _packets(source, stream),
      _packets(out, stream),
    ).wait;
    var worst = 0.0;
    var different = want.length == got.length ? 0 : -1;
    if (different == 0) {
      for (var i = 0; i < want.length; i++) {
        if (want[i].rest != got[i].rest) different++;
        final off = (want[i].pts - got[i].pts).abs();
        if (!(off <= worst)) worst = off;
      }
    }
    _check(
      '$name: $stream identical (${want.length} packets)',
      want.isNotEmpty && different == 0,
      'want ${want.length}, got ${got.length}, different $different',
    );
    // Movie-level times are whole milliseconds, hence the allowance.
    _check('$name: $stream timing', worst <= 0.001, 'off by ${worst}s');
  }

  final decode = await Process.run('ffmpeg', [
    '-v', 'error', '-xerror', '-i', out, '-f', 'null', '-', //
  ]);
  final errors = (decode.stderr as String).trim();
  _check(
    '$name: decodes cleanly',
    decode.exitCode == 0 && errors.isEmpty,
    errors,
  );

  final title = await _run('ffprobe', [
    '-v', 'error', '-show_entries', 'format_tags=title', //
    '-of', 'csv=p=0', out, //
  ]);
  _check('$name: title kept', title.trim() == '标题 $name', title.trim());
}

void main(List<String> args) async {
  final dir = Directory.systemTemp.createTempSync('mp4_joiner_');
  String at(String name) => '${dir.path}${Platform.pathSeparator}$name';

  // Same shape as bilibili's files: one track each, fragmented, index-free.
  Future<void> make(
    String name,
    List<String> codec, {
    double delay = 0,
    String header = 'empty_moov',
  }) => _run(
    'ffmpeg',
    [
      '-v', 'error', '-y', '-f', 'lavfi', //
      '-i', name.startsWith('v') ? 'testsrc2=s=320x180:r=30:d=3' : 'sine=d=3', //
      ...codec, //
      if (delay != 0) ...['-output_ts_offset', '$delay'],
      '-movflags', '+frag_keyframe+$header+default_base_moof', //
      '-frag_duration', '1000000', '-f', 'mp4', at(name), //
    ],
  );

  try {
    const x264 = ['-c:v', 'libx264', '-g', '30', '-bf', '3', '-threads', '2'];
    await Future.wait([
      make('v_h264', x264),
      make('v_hev1', [
        '-c:v', 'libx265', '-tag:v', 'hev1', //
        '-x265-params', 'log-level=error:keyint=30:pools=2', //
      ]),
      make('a_aac', ['-c:a', 'aac']),
      make('a_flac', ['-c:a', 'flac', '-strict', '-2']),
      // ffmpeg cannot describe Dolby audio before it has seen some.
      make('a_eac3', ['-c:a', 'eac3'], header: 'delay_moov'),
      make('a_late', ['-c:a', 'aac'], delay: 0.5),
    ]);

    await Future.wait([
      _verify('h264+aac', at('v_h264'), at('a_aac'), at('1.mp4')),
      _verify('hevc+flac', at('v_hev1'), at('a_flac'), at('2.mp4')),
      _verify('h264+eac3', at('v_h264'), at('a_eac3'), at('3.mp4')),
    ]);
    await Future.wait([
      _verify('late audio', at('v_h264'), at('a_late'), at('4.mp4')),
      _verify('no audio', at('v_h264'), null, at('5.mp4')),
      _verify('over 4 GB', at('v_h264'), at('a_aac'), at('6.mp4'), large: true),
    ]);

    final tag = await _run('ffprobe', [
      '-v', 'error', '-select_streams', 'v:0', //
      '-show_entries', 'stream=codec_tag_string', '-of', 'csv=p=0', //
      at('2.mp4'), //
    ]);
    _check('hevc relabelled hvc1', tag.trim() == 'hvc1', tag.trim());

    void mustRefuse(String name, List<int> bytes) {
      final bad = File(at('bad'))..writeAsBytesSync(bytes);
      final out = at('bad.mp4');
      Object? error;
      try {
        joinMp4Sync(inputs: [bad.path, at('a_aac')], outPath: out);
      } catch (e) {
        error = e;
      }
      _check('$name: refused', error is Mp4JoinException, '$error');
      _check(
        '$name: nothing left behind',
        !File(out).existsSync() && !File('$out.part').existsSync(),
      );
    }

    final whole = File(at('v_h264')).readAsBytesSync();
    mustRefuse('unfinished download', whole.sublist(0, whole.length * 2 ~/ 3));
    mustRefuse('empty file', const []);
    mustRefuse('not a video', List.filled(4096, 0x41));

    if (args.isNotEmpty) {
      final found = Directory(args.first)
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('video.m4s'));
      for (final (i, video) in found.indexed) {
        final audio = File('${video.parent.path}/audio.m4s');
        await _verify(
          'real download ${i + 1}',
          video.path,
          audio.existsSync() ? audio.path : null,
          at('real$i.mp4'),
        );
      }
    }
  } finally {
    dir.deleteSync(recursive: true);
  }

  stdout.writeln('\n$_passed passed, $_failed failed');
  exitCode = _failed == 0 ? 0 : 1;
}
