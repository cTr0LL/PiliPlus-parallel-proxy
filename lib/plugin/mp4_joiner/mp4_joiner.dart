/// Combines bilibili's separate video and audio files into one ordinary MP4.
///
/// DASH downloads arrive as two *fragmented* MP4s: a `moov` describing the
/// codec, then many `moof` + `mdat` pairs. This rewrites them as a single
/// *progressive* MP4 (one sample table, index at the front), which is what
/// galleries, editors and other players expect.
///
/// Nothing is re-encoded. The codec description (`stsd`) and every sample are
/// copied byte for byte, so H.264, HEVC, AV1, AAC, FLAC and Dolby audio are all
/// handled without this file knowing about any of them.
///
/// Pure Dart with no Flutter dependency, so `tool/mp4_joiner/selftest.dart` can
/// check it against ffmpeg on a PC. IO is synchronous: call it in an isolate.
library;

import 'dart:convert' show latin1, utf8;
import 'dart:io';
import 'dart:math' show max, min;
import 'dart:typed_data';

/// The input is damaged, incomplete, or laid out in a way this cannot read.
class Mp4JoinException implements Exception {
  const Mp4JoinException(this.message);

  final String message;

  @override
  String toString() => 'Mp4JoinException: $message';
}

/// Text stored in the file, shown by players and file managers.
typedef Mp4Tags = ({String? title, String? artist, String? comment});

/// Writes the first track of each of [inputs] into [outPath].
///
/// Pass the video file first, then the audio file if there is one. The result
/// is built next to [outPath] and renamed into place at the end, so a failure
/// never leaves a half-written MP4 behind.
///
/// Throws [Mp4JoinException] when an input cannot be used, including when its
/// download never finished.
void joinMp4Sync({
  required List<String> inputs,
  required String outPath,
  Mp4Tags? tags,
  DateTime? created,
  void Function(int written, int total)? onProgress,
  bool forceLargeOffsets = false,
}) {
  if (inputs.isEmpty) throw const Mp4JoinException('no input files');

  final tracks = <_Track>[];
  final partFile = File('$outPath.part');
  RandomAccessFile? out;
  var finished = false;
  try {
    for (final path in inputs) {
      tracks.add(_Track.open(path));
    }
    final chunks = _interleave(tracks);
    final mediaBytes = tracks.fold(0, (sum, t) => sum + t.totalBytes);

    // The offsets in `moov` depend on its own size, but its size does not
    // depend on the offsets: lay it out once to measure, once for real.
    final ftyp = _ftyp();
    final large = forceLargeOffsets || mediaBytes > 0xF0000000;
    final mdatHeader = large ? 16 : 8;
    Uint8List moovAt(int dataStart) {
      var offset = dataStart;
      for (final t in tracks) {
        t.chunkOffsets.clear();
      }
      for (final c in chunks) {
        c.track.chunkOffsets.add(offset);
        offset += c.bytes;
      }
      return _moov(tracks, tags, created ?? DateTime.now(), large);
    }

    final moovSize = moovAt(0).length;
    final moov = moovAt(ftyp.length + moovSize + mdatHeader);
    if (moov.length != moovSize) {
      throw const Mp4JoinException('internal error: index size changed');
    }

    out = partFile.openSync(mode: FileMode.write)
      ..writeFromSync(ftyp)
      ..writeFromSync(moov);
    final header = _Writer();
    if (large) {
      header
        ..u32(1)
        ..type('mdat')
        ..u64(mediaBytes + 16);
    } else {
      header
        ..u32(mediaBytes + 8)
        ..type('mdat');
    }
    out.writeFromSync(header.take());

    final buffer = Uint8List(1 << 20);
    var written = 0;
    for (final c in chunks) {
      c.track.copySamples(c.first, c.count, out, buffer);
      written += c.bytes;
      onProgress?.call(written, mediaBytes);
    }
    out
      ..flushSync()
      ..closeSync();
    out = null;
    partFile.renameSync(outPath);
    finished = true;
  } finally {
    out?.closeSync();
    for (final t in tracks) {
      t.file.closeSync();
    }
    if (!finished && partFile.existsSync()) partFile.deleteSync();
  }
}

// ---------------------------------------------------------------------------
// Reading

typedef _Box = ({String type, int start, int body, int end});

Iterable<_Box> _boxes(ByteData d, int from, int to) sync* {
  var p = from;
  while (p + 8 <= to) {
    var size = d.getUint32(p);
    final type = _fourcc(d, p + 4);
    var header = 8;
    if (size == 1) {
      if (p + 16 > to) break;
      size = d.getUint64(p + 8);
      header = 16;
    } else if (size == 0) {
      size = to - p;
    }
    if (size < header || p + size > to) {
      throw Mp4JoinException('damaged "$type" box');
    }
    yield (type: type, start: p, body: p + header, end: p + size);
    p += size;
  }
}

_Box? _child(ByteData d, _Box parent, String type) {
  for (final b in _boxes(d, parent.body, parent.end)) {
    if (b.type == type) return b;
  }
  return null;
}

_Box _need(ByteData d, _Box parent, String type) =>
    _child(d, parent, type) ??
    (throw Mp4JoinException('missing "$type" in "${parent.type}"'));

String _fourcc(ByteData d, int at) =>
    latin1.decode(Uint8List.sublistView(d, at, at + 4));

Uint8List _copy(ByteData d, int from, int to) =>
    Uint8List.fromList(Uint8List.sublistView(d, from, to));

/// One track of one input: its codec description plus where every sample is.
class _Track {
  _Track._(this.file, this._length);

  factory _Track.open(String path) {
    final RandomAccessFile file;
    try {
      file = File(path).openSync();
    } on FileSystemException catch (e) {
      throw Mp4JoinException('cannot open input: ${e.message}');
    }
    try {
      return _Track._(file, file.lengthSync()).._parse();
    } catch (_) {
      file.closeSync();
      rethrow;
    }
  }

  static const _notSync = 0x00010000;

  final RandomAccessFile file;
  final int _length;

  late int _id;
  late bool isVideo;
  late int timescale;
  late Uint8List language;

  /// `tkhd` from its layer field on: volume, rotation matrix, display size.
  late Uint8List headerTail;
  late Uint8List hdlr;
  late Uint8List mediaHeader;
  late Uint8List stsd;

  // Source edit list, in this track's timescale.
  int _editMediaTime = 0;
  int _editDelay = 0;

  int _defaultDuration = 0;
  int _defaultSize = 0;
  int _defaultFlags = 0;

  int? _firstDts;
  int mediaDuration = 0;
  int totalBytes = 0;
  final offsets = <int>[];
  final sizes = <int>[];
  final durations = <int>[];
  final compositionOffsets = <int>[];
  final syncFlags = <bool>[];

  final chunkOffsets = <int>[];
  final chunkCounts = <int>[];

  /// How far the output must shift this track so it starts when the source
  /// did. Negative skips media (B-frame delay, encoder priming); positive waits.
  int get startShift => (_firstDts ?? 0) - _editMediaTime + _editDelay;

  /// When the last sample to be *shown* ends, in media time. Reordered frames
  /// can be shown after the last decode time, so [mediaDuration] is too short
  /// here: using it makes players drop the final frames.
  late final int mediaEnd = () {
    var end = 0;
    var time = 0;
    for (var i = 0; i < durations.length; i++) {
      end = max(end, time + compositionOffsets[i] + durations[i]);
      time += durations[i];
    }
    return end;
  }();

  int get playDuration => mediaEnd + startShift;

  void _parse() {
    var sawMoov = false;
    final header = ByteData(16);
    var p = 0;
    while (p + 8 <= _length) {
      final got = (file..setPositionSync(p)).readIntoSync(
        Uint8List.sublistView(header),
      );
      var size = header.getUint32(0);
      final type = _fourcc(header, 4);
      var headerSize = 8;
      if (size == 1 && got == 16) {
        size = header.getUint64(8);
        headerSize = 16;
      } else if (size == 0) {
        size = _length - p;
      }
      if (size < headerSize) throw Mp4JoinException('damaged "$type" box');
      if (p + size > _length) {
        throw const Mp4JoinException('file is incomplete');
      }
      if (type == 'moov' || type == 'moof') {
        final data = ByteData.sublistView(
          (file..setPositionSync(p)).readSync(size),
        );
        final box = (type: type, start: 0, body: headerSize, end: size);
        if (type == 'moov') {
          _readMoov(data, box);
          sawMoov = true;
        } else {
          if (!sawMoov) throw const Mp4JoinException('data before the header');
          _readMoof(data, box, p);
        }
      }
      p += size;
    }
    if (!sawMoov) throw const Mp4JoinException('not an MP4 file');
    if (sizes.isEmpty) {
      throw const Mp4JoinException('no fragments (not a DASH file?)');
    }
  }

  void _readMoov(ByteData d, _Box moov) {
    final trak = _need(d, moov, 'trak');
    final mdia = _need(d, trak, 'mdia');
    final minf = _need(d, mdia, 'minf');

    final hdlrBox = _need(d, mdia, 'hdlr');
    hdlr = _copy(d, hdlrBox.start, hdlrBox.end);
    final handler = _fourcc(d, hdlrBox.body + 8);
    isVideo = handler == 'vide';
    if (!isVideo && handler != 'soun') {
      throw Mp4JoinException('unexpected "$handler" track');
    }

    final header = _need(d, minf, isVideo ? 'vmhd' : 'smhd');
    mediaHeader = _copy(d, header.start, header.end);

    final tkhd = _need(d, trak, 'tkhd').body;
    final wideTkhd = d.getUint8(tkhd) == 1;
    _id = d.getUint32(tkhd + (wideTkhd ? 20 : 12));
    final tail = tkhd + (wideTkhd ? 44 : 32);
    headerTail = _copy(d, tail, tail + 52);

    final mdhd = _need(d, mdia, 'mdhd').body;
    final wideMdhd = d.getUint8(mdhd) == 1;
    timescale = d.getUint32(mdhd + (wideMdhd ? 20 : 12));
    final lang = mdhd + (wideMdhd ? 32 : 20);
    language = _copy(d, lang, lang + 2);
    if (timescale == 0) throw const Mp4JoinException('track has no timescale');

    final stsdBox = _need(d, _need(d, minf, 'stbl'), 'stsd');
    stsd = _copy(d, stsdBox.start, stsdBox.end);
    _preferHvc1(stsd);

    final mvhd = _need(d, moov, 'mvhd').body;
    final movieTimescale = d.getUint32(
      mvhd + (d.getUint8(mvhd) == 1 ? 20 : 12),
    );
    if (_child(d, trak, 'edts') case final edts?) {
      if (_child(d, edts, 'elst') case final elst?) {
        _readEdits(d, elst.body, movieTimescale);
      }
    }

    if (_child(d, moov, 'mvex') case final mvex?) {
      for (final trex in _boxes(d, mvex.body, mvex.end)) {
        if (trex.type == 'trex' && d.getUint32(trex.body + 4) == _id) {
          _defaultDuration = d.getUint32(trex.body + 12);
          _defaultSize = d.getUint32(trex.body + 16);
          _defaultFlags = d.getUint32(trex.body + 20);
        }
      }
    }
  }

  void _readEdits(ByteData d, int elst, int movieTimescale) {
    final wide = d.getUint8(elst) == 1;
    final count = d.getUint32(elst + 4);
    var p = elst + 8;
    for (var i = 0; i < count; i++) {
      final duration = wide ? d.getUint64(p) : d.getUint32(p);
      final mediaTime = wide ? d.getInt64(p + 8) : d.getInt32(p + 4);
      if (mediaTime >= 0) {
        _editMediaTime = mediaTime;
        return;
      }
      if (movieTimescale > 0) {
        _editDelay += duration * timescale ~/ movieTimescale;
      }
      p += wide ? 20 : 12;
    }
  }

  void _readMoof(ByteData d, _Box moof, int moofStart) {
    var firstTraf = true;
    for (final traf in _boxes(d, moof.body, moof.end)) {
      if (traf.type != 'traf') continue;
      final isFirst = firstTraf;
      firstTraf = false;

      final tfhd = _need(d, traf, 'tfhd').body;
      if (d.getUint32(tfhd + 4) != _id) continue;
      final flags = d.getUint32(tfhd) & 0xFFFFFF;
      var p = tfhd + 8;
      var base = moofStart;
      if (flags & 0x01 != 0) {
        base = d.getUint64(p);
        p += 8;
      } else if (flags & 0x020000 == 0 && !isFirst) {
        throw const Mp4JoinException('unsupported fragment layout');
      }
      if (flags & 0x02 != 0) p += 4;
      var duration = _defaultDuration;
      var size = _defaultSize;
      var sampleFlags = _defaultFlags;
      if (flags & 0x08 != 0) {
        duration = d.getUint32(p);
        p += 4;
      }
      if (flags & 0x10 != 0) {
        size = d.getUint32(p);
        p += 4;
      }
      if (flags & 0x20 != 0) sampleFlags = d.getUint32(p);

      if (_child(d, traf, 'tfdt') case final tfdt?) {
        _alignTo(
          d.getUint8(tfdt.body) == 1
              ? d.getUint64(tfdt.body + 4)
              : d.getUint32(tfdt.body + 4),
        );
      }

      var position = base;
      for (final trun in _boxes(d, traf.body, traf.end)) {
        if (trun.type == 'trun') {
          position = _readTrun(
            d, trun.body, base, position, duration, size, sampleFlags, //
          );
        }
      }
    }
  }

  /// Moves to the decode time a fragment states, absorbing any gap or overlap
  /// since the previous one into its last sample. Without this a stream with a
  /// missing moment would drift out of sync from there on.
  void _alignTo(int decodeTime) {
    final first = _firstDts ??= decodeTime;
    final gap = decodeTime - first - mediaDuration;
    if (gap == 0) return;
    final last = durations.isEmpty ? -1 : durations.last + gap;
    if (last < 0) throw const Mp4JoinException('fragments are out of order');
    durations.last = last;
    mediaDuration += gap;
  }

  int _readTrun(
    ByteData d,
    int trun,
    int base,
    int position,
    int defaultDuration,
    int defaultSize,
    int defaultFlags,
  ) {
    final flags = d.getUint32(trun) & 0xFFFFFF;
    final count = d.getUint32(trun + 4);
    var p = trun + 8;
    if (flags & 0x01 != 0) {
      position = base + d.getInt32(p);
      p += 4;
    }
    int? firstFlags;
    if (flags & 0x04 != 0) {
      firstFlags = d.getUint32(p);
      p += 4;
    }
    for (var i = 0; i < count; i++) {
      var duration = defaultDuration;
      var size = defaultSize;
      var sampleFlags = i == 0 ? firstFlags ?? defaultFlags : defaultFlags;
      var composition = 0;
      if (flags & 0x100 != 0) {
        duration = d.getUint32(p);
        p += 4;
      }
      if (flags & 0x200 != 0) {
        size = d.getUint32(p);
        p += 4;
      }
      if (flags & 0x400 != 0) {
        sampleFlags = d.getUint32(p);
        p += 4;
      }
      if (flags & 0x800 != 0) {
        // Version 0 calls this unsigned, but writers put negatives there too.
        composition = d.getInt32(p);
        p += 4;
      }
      if (position < 0 || position + size > _length) {
        throw const Mp4JoinException('file is incomplete');
      }
      offsets.add(position);
      sizes.add(size);
      durations.add(duration);
      compositionOffsets.add(composition);
      syncFlags.add(sampleFlags & _notSync == 0);
      position += size;
      totalBytes += size;
      mediaDuration += duration;
    }
    return position;
  }

  void copySamples(
    int first,
    int count,
    RandomAccessFile out,
    Uint8List buffer,
  ) {
    final end = first + count;
    var i = first;
    while (i < end) {
      // Samples of a fragment sit side by side; read each run in one go.
      final start = offsets[i];
      var stop = start + sizes[i++];
      while (i < end && offsets[i] == stop) {
        stop += sizes[i++];
      }
      file.setPositionSync(start);
      var left = stop - start;
      while (left > 0) {
        final got = file.readIntoSync(buffer, 0, min(left, buffer.length));
        if (got <= 0) throw const Mp4JoinException('file is incomplete');
        out.writeFromSync(buffer, 0, got);
        left -= got;
      }
    }
  }
}

/// Relabels HEVC from `hev1` to `hvc1`, which Apple players and some TVs insist
/// on. Only valid when the header itself carries the parameter sets.
void _preferHvc1(Uint8List stsd) {
  final d = ByteData.sublistView(stsd);
  const entry = 16; // box header, version + flags, entry count
  if (stsd.length < entry + 86 || _fourcc(d, entry + 4) != 'hev1') return;
  final end = entry + d.getUint32(entry);
  if (end > stsd.length) return;
  for (final box in _boxes(d, entry + 86, end)) {
    if (box.type != 'hvcC' || box.end - box.body < 23) continue;
    final found = <int>{};
    var p = box.body + 23;
    for (var i = d.getUint8(box.body + 22); i > 0 && p + 3 <= box.end; i--) {
      final units = d.getUint16(p + 1);
      if (units > 0) found.add(d.getUint8(p) & 0x3F);
      p += 3;
      for (var u = 0; u < units && p + 2 <= box.end; u++) {
        p += 2 + d.getUint16(p);
      }
    }
    if (found.containsAll(const {32, 33, 34})) {
      stsd.setRange(entry + 4, entry + 8, latin1.encode('hvc1'));
    }
  }
}

// ---------------------------------------------------------------------------
// Writing

typedef _Chunk = ({_Track track, int first, int count, int bytes});

/// Splits every track into runs of about half a second and orders them by time,
/// so a player reads picture and sound together instead of seeking between them.
List<_Chunk> _interleave(List<_Track> tracks) {
  final timed = <({double at, int order, _Chunk chunk})>[];
  for (final (order, t) in tracks.indexed) {
    final span = t.timescale ~/ 2;
    var first = 0;
    var time = 0;
    var chunkTime = 0;
    var bytes = 0;
    for (var i = 0; i < t.sizes.length; i++) {
      bytes += t.sizes[i];
      time += t.durations[i];
      if (time - chunkTime >= span || i == t.sizes.length - 1) {
        final count = i + 1 - first;
        t.chunkCounts.add(count);
        timed.add((
          at: chunkTime / t.timescale,
          order: order,
          chunk: (track: t, first: first, count: count, bytes: bytes),
        ));
        first = i + 1;
        chunkTime = time;
        bytes = 0;
      }
    }
  }
  timed.sort((a, b) {
    final byTime = a.at.compareTo(b.at);
    return byTime != 0 ? byTime : a.order.compareTo(b.order);
  });
  return [for (final e in timed) e.chunk];
}

const _movieTimescale = 1000;

int _toMovie(int value, int timescale) =>
    (value * _movieTimescale + timescale ~/ 2) ~/ timescale;

class _Writer {
  final _out = BytesBuilder();

  void u8(int v) => _out.addByte(v);
  void u16(int v) => _out.add([v >> 8 & 0xFF, v & 0xFF]);
  void u32(int v) =>
      _out.add([v >> 24 & 0xFF, v >> 16 & 0xFF, v >> 8 & 0xFF, v & 0xFF]);
  void u64(int v) {
    u32(v >> 32 & 0xFFFFFFFF);
    u32(v & 0xFFFFFFFF);
  }

  void type(String fourcc) => _out.add(latin1.encode(fourcc));
  void bytes(List<int> v) => _out.add(v);
  void zeros(int count) => _out.add(Uint8List(count));

  Uint8List take() => _out.takeBytes();
}

Uint8List _box(String type, void Function(_Writer w) body) {
  final inner = _Writer();
  body(inner);
  final data = inner.take();
  return (_Writer()
        ..u32(data.length + 8)
        ..type(type)
        ..bytes(data))
      .take();
}

Uint8List _fullBox(
  String type,
  void Function(_Writer w) body, {
  int version = 0,
  int flags = 0,
}) => _box(type, (w) {
  w.u32(version << 24 | flags);
  body(w);
});

Uint8List _ftyp() => _box('ftyp', (w) {
  w
    ..type('isom')
    ..u32(0x200)
    ..type('isom')
    ..type('iso2')
    ..type('mp41');
});

Uint8List _moov(
  List<_Track> tracks,
  Mp4Tags? tags,
  DateTime created,
  bool large,
) {
  // MP4 counts seconds from 1904.
  final time =
      (created.millisecondsSinceEpoch ~/ 1000 + 2082844800) & 0xFFFFFFFF;
  final duration = tracks
      .map((t) => _toMovie(t.playDuration, t.timescale))
      .reduce(max);
  return _box('moov', (w) {
    w.bytes(
      _fullBox('mvhd', (w) {
        w
          ..u32(time)
          ..u32(time)
          ..u32(_movieTimescale)
          ..u32(duration)
          ..u32(0x00010000) // normal speed
          ..u16(0x0100) // full volume
          ..zeros(10);
        for (final v in const [0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 1 << 30]) {
          w.u32(v);
        }
        w
          ..zeros(24)
          ..u32(tracks.length + 1);
      }),
    );
    for (final (i, t) in tracks.indexed) {
      w.bytes(_trak(t, i + 1, time, large));
    }
    if (tags != null) w.bytes(_udta(tags));
  });
}

Uint8List _trak(_Track t, int id, int time, bool large) => _box('trak', (w) {
  w.bytes(
    _fullBox('tkhd', flags: 3, (w) {
      w
        ..u32(time)
        ..u32(time)
        ..u32(id)
        ..u32(0)
        ..u32(_toMovie(t.playDuration, t.timescale))
        ..zeros(8)
        ..bytes(t.headerTail);
    }),
  );

  final shift = t.startShift;
  if (shift != 0) {
    final delay = shift > 0 ? _toMovie(shift, t.timescale) : 0;
    w.bytes(
      _box('edts', (w) {
        w.bytes(
          _fullBox('elst', (w) {
            w.u32(delay > 0 ? 2 : 1);
            if (delay > 0) {
              w
                ..u32(delay)
                ..u32(0xFFFFFFFF)
                ..u32(0x00010000);
            }
            w
              ..u32(_toMovie(min(t.playDuration, t.mediaEnd), t.timescale))
              ..u32(max(-shift, 0))
              ..u32(0x00010000);
          }),
        );
      }),
    );
  }

  w.bytes(
    _box('mdia', (w) {
      final wide = t.mediaDuration > 0xFFFFFFFF;
      w
        ..bytes(
          _fullBox('mdhd', version: wide ? 1 : 0, (w) {
            final field = wide ? w.u64 : w.u32;
            field(time);
            field(time);
            w.u32(t.timescale);
            field(t.mediaDuration);
            w
              ..bytes(t.language)
              ..u16(0);
          }),
        )
        ..bytes(t.hdlr)
        ..bytes(
          _box('minf', (w) {
            w
              ..bytes(t.mediaHeader)
              ..bytes(
                _box('dinf', (w) {
                  w.bytes(
                    _fullBox('dref', (w) {
                      w
                        ..u32(1)
                        ..bytes(_fullBox('url ', flags: 1, (_) {}));
                    }),
                  );
                }),
              )
              ..bytes(_stbl(t, large));
          }),
        );
    }),
  );
});

Uint8List _stbl(_Track t, bool large) => _box('stbl', (w) {
  w
    ..bytes(t.stsd)
    ..bytes(_runs('stts', t.durations));
  if (t.compositionOffsets.any((v) => v != 0)) {
    w.bytes(
      _runs(
        'ctts',
        t.compositionOffsets,
        version: t.compositionOffsets.any((v) => v < 0) ? 1 : 0,
      ),
    );
  }
  if (t.isVideo && t.syncFlags.contains(false)) {
    w.bytes(
      _fullBox('stss', (w) {
        w.u32(t.syncFlags.where((v) => v).length);
        for (var i = 0; i < t.syncFlags.length; i++) {
          if (t.syncFlags[i]) w.u32(i + 1);
        }
      }),
    );
  }
  w
    ..bytes(
      _fullBox('stsc', (w) {
        final runs = <(int, int)>[];
        for (final (i, count) in t.chunkCounts.indexed) {
          if (runs.isEmpty || runs.last.$2 != count) runs.add((i + 1, count));
        }
        w.u32(runs.length);
        for (final (chunk, count) in runs) {
          w
            ..u32(chunk)
            ..u32(count)
            ..u32(1);
        }
      }),
    )
    ..bytes(
      _fullBox('stsz', (w) {
        w
          ..u32(0)
          ..u32(t.sizes.length);
        t.sizes.forEach(w.u32);
      }),
    )
    ..bytes(
      _fullBox(large ? 'co64' : 'stco', (w) {
        w.u32(t.chunkOffsets.length);
        t.chunkOffsets.forEach(large ? w.u64 : w.u32);
      }),
    );
});

/// A table of (repeat count, value) pairs.
Uint8List _runs(String type, List<int> values, {int version = 0}) {
  final counts = <int>[];
  final runs = <int>[];
  for (final v in values) {
    if (runs.isNotEmpty && runs.last == v) {
      counts.last++;
    } else {
      runs.add(v);
      counts.add(1);
    }
  }
  return _fullBox(type, version: version, (w) {
    w.u32(runs.length);
    for (var i = 0; i < runs.length; i++) {
      w
        ..u32(counts[i])
        ..u32(runs[i]);
    }
  });
}

Uint8List _udta(Mp4Tags tags) => _box('udta', (w) {
  w.bytes(
    _fullBox('meta', (w) {
      w
        ..bytes(
          _fullBox('hdlr', (w) {
            w
              ..u32(0)
              ..type('mdir')
              ..type('appl')
              ..zeros(9);
          }),
        )
        ..bytes(
          _box('ilst', (w) {
            for (final (key, value) in [
              ('\u00A9nam', tags.title),
              ('\u00A9ART', tags.artist),
              ('\u00A9cmt', tags.comment),
            ]) {
              if (value == null || value.isEmpty) continue;
              w.bytes(
                _box(key, (w) {
                  w.bytes(
                    _box('data', (w) {
                      w
                        ..u32(1) // UTF-8 text
                        ..u32(0)
                        ..bytes(utf8.encode(value));
                    }),
                  );
                }),
              );
            }
          }),
        );
    }),
  );
});
