// Reads what is needed from a photo file without decoding it: which way is
// up, when it was taken, and which JPEG pictures a NEF (Nikon RAW) carries
// inside. Pure Dart, and strictly read-only: files are opened with
// FileMode.read and nothing else.
//
// A NEF is a TIFF file. The camera puts its own finished JPEG inside,
// usually in full size (a "SubIFD"), plus smaller ones (the maker note's
// preview, the thumbnail). Their size in the TIFF tags is often missing or
// wrong, so it is read from the JPEG itself.
//
// Every offset in a file can be nonsense (cut off, damaged, made up), so
// all reading goes through [_Bytes], which refuses to read outside the
// file, and every list and chain has a limit.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../core/photos/photo_library.dart';

/// Below this many pixels on the long side, the picture inside a RAW file
/// is called small: too small to judge sharpness.
const int kSmallPreviewSide = 1600;

/// Why a file cannot be shown as it should.
enum PhotoProblem {
  /// The file is gone or cannot be opened.
  missing,
  empty,

  /// Neither a JPEG nor a NEF, whatever the name says.
  notAPhoto,

  /// The end of the file is missing.
  cutOff,

  /// A RAW file without any JPEG picture inside.
  noPicture,

  /// A RAW file with only a small JPEG picture inside.
  smallPicture,
}

/// A JPEG picture inside a file.
class InnerJpeg {
  const InnerJpeg(this.offset, this.length, this.width, this.height);
  final int offset, length, width, height;
  int get longSide => math.max(width, height);

  @override
  String toString() => '$width x $height ($length bytes)';
}

class PhotoInfo {
  const PhotoInfo({
    this.width = 0,
    this.height = 0,
    this.orientation = 1,
    this.taken,
    this.camera,
    this.pictures = const [],
    this.problem,
    this.print,
  });

  /// Of the picture as stored (before turning): the RAW's own size, or the
  /// JPEG's. 0 when unknown.
  final int width, height;

  /// The camera's note on which way is up, 1 to 8 (EXIF); 1: as it is.
  final int orientation;
  final String? taken;
  final String? camera;

  /// RAW: the JPEG pictures inside, biggest first.
  final List<InnerJpeg> pictures;
  final PhotoProblem? problem;

  /// SHA-256 over the size and three pieces of the file: enough to tell
  /// photos apart without reading gigabytes.
  final String? print;

  InnerJpeg? get best => pictures.firstOrNull;

  /// The smallest picture inside that is at least [side] pixels long and
  /// has the same shape as the best one (some cameras add black bars).
  InnerJpeg? atLeast(int side) {
    final b = best;
    if (b == null) return null;
    final shape = b.width / b.height;
    for (final j in pictures.reversed) {
      if (j.longSide >= side && (j.width / j.height / shape - 1).abs() < .03) {
        return j;
      }
    }
    return b;
  }
}

/// Reads [path]. Never throws: what is wrong is in [PhotoInfo.problem].
PhotoInfo readPhotoInfo(String path, PhotoKind kind) {
  RandomAccessFile? raf;
  try {
    raf = File(path).openSync(mode: FileMode.read);
    final b = _Bytes(raf, raf.lengthSync());
    final print = _fingerprint(b);
    if (b.length == 0) return PhotoInfo(problem: PhotoProblem.empty, print: print);
    try {
      final info = _read(b, kind);
      return PhotoInfo(
          width: info.width,
          height: info.height,
          orientation: info.orientation,
          taken: info.taken,
          camera: info.camera,
          pictures: info.pictures,
          problem: info.problem,
          print: print);
    } on _Outside {
      return PhotoInfo(problem: PhotoProblem.cutOff, print: print);
    }
  } on FileSystemException {
    return const PhotoInfo(problem: PhotoProblem.missing);
  } finally {
    try {
      raf?.closeSync();
    } catch (_) {}
  }
}

/// The JPEG to show for a file, upright-marked: for a RAW the picture
/// inside (the best one, or the smallest of at least [minSide] pixels), for
/// a JPEG the file itself. Null when there is none.
Uint8List? readPicture(String path, PhotoKind kind, PhotoInfo info,
    {int? minSide}) {
  try {
    if (info.pictures.isEmpty) {
      if (info.problem == PhotoProblem.noPicture ||
          info.problem == PhotoProblem.notAPhoto) {
        return null;
      }
      return File(path).readAsBytesSync();
    }
    final j = minSide == null ? info.best! : info.atLeast(minSide)!;
    final raf = File(path).openSync(mode: FileMode.read);
    try {
      raf.setPositionSync(j.offset);
      return withOrientation(raf.readSync(j.length), info.orientation);
    } finally {
      raf.closeSync();
    }
  } on FileSystemException {
    return null;
  }
}

/// [jpeg] with a camera note that says which way is up, so that every
/// decoder turns it. The picture inside a RAW file has none of its own; one
/// that has keeps it.
Uint8List withOrientation(Uint8List jpeg, int orientation) {
  if (orientation <= 1 || orientation > 8 || jpeg.length < 4) return jpeg;
  if (_jpegOrientation(jpeg) != null) return jpeg;
  final note = <int>[
    0xFF, 0xE1, 0, 34, // APP1, 34 bytes
    0x45, 0x78, 0x69, 0x66, 0, 0, // "Exif"
    0x4D, 0x4D, 0, 42, 0, 0, 0, 8, // big-endian TIFF, first list at 8
    0, 1, 0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, orientation, 0, 0, // one entry
    0, 0, 0, 0, // no more lists
  ];
  return (BytesBuilder(copy: false)
        ..add(Uint8List.sublistView(jpeg, 0, 2))
        ..add(note)
        ..add(Uint8List.sublistView(jpeg, 2)))
      .takeBytes();
}

int? _jpegOrientation(Uint8List jpeg) {
  try {
    final info = _Exif();
    _walkJpeg(_Bytes.memory(jpeg), 0, jpeg.length, info);
    return info.orientation;
  } on _Outside {
    return null;
  }
}

// Reading -----------------------------------------------------------------------

PhotoInfo _read(_Bytes b, PhotoKind kind) {
  if (b.length < 12) return const PhotoInfo(problem: PhotoProblem.notAPhoto);
  if (b.u8(0) == 0xFF && b.u8(1) == 0xD8) {
    // Also a JPEG that somebody named .nef.
    final exif = _Exif();
    final size = _walkJpeg(b, 0, b.length, exif);
    return PhotoInfo(
      width: size?.$1 ?? 0,
      height: size?.$2 ?? 0,
      orientation: exif.orientation ?? 1,
      taken: exif.takenText,
      camera: exif.camera,
      problem:
          size == null || !_hasEnd(b, exif.pictureAt) ? PhotoProblem.cutOff : null,
    );
  }
  final tiff = _Tiff.at(b, 0);
  if (tiff == null || kind == PhotoKind.jpeg) {
    return const PhotoInfo(problem: PhotoProblem.notAPhoto);
  }
  final exif = _Exif();
  final found = _Pictures();
  tiff.walk(exif, found);
  final pictures = <InnerJpeg>[];
  var cut = found.end > b.length;
  for (final (offset, length) in found.places) {
    if (offset < 0 || length < 100 || offset >= b.length) continue;
    if (offset + length > b.length) {
      cut = true;
      continue;
    }
    try {
      final size = _walkJpeg(b, offset, length, null);
      if (size == null || pictures.any((x) => x.offset == offset)) continue;
      pictures.add(InnerJpeg(offset, length, size.$1, size.$2));
    } on _Outside {
      continue;
    }
  }
  pictures.sort((x, y) =>
      (y.width * y.height).compareTo(x.width * x.height));
  final best = pictures.firstOrNull;
  return PhotoInfo(
    width: found.width > 0 ? found.width : best?.width ?? 0,
    height: found.height > 0 ? found.height : best?.height ?? 0,
    orientation: exif.orientation ?? 1,
    taken: exif.takenText,
    camera: exif.camera,
    pictures: pictures,
    problem: cut
        ? PhotoProblem.cutOff
        : best == null
            ? PhotoProblem.noPicture
            : best.longSide < kSmallPreviewSide
                ? PhotoProblem.smallPicture
                : null,
  );
}

/// The end mark of a JPEG in the last part of the file, after [from] (the
/// thumbnail in the camera's note has an end mark too). Cameras put whole
/// extra pictures behind the main one: then the last one's mark counts.
bool _hasEnd(_Bytes b, int from) {
  final n = math.min(b.length - from, 256 * 1024);
  final tail = b.read(b.length - n, n);
  for (var i = tail.length - 2; i >= 0; i--) {
    if (tail[i] == 0xFF && tail[i + 1] == 0xD9) return true;
  }
  return false;
}

/// Goes through the parts of the JPEG at [start] up to its picture data.
/// Returns width and height, null when it is no picture a screen can show
/// (the RAW data itself is stored as a lossless JPEG in some files).
(int, int)? _walkJpeg(_Bytes b, int start, int length, _Exif? exif) {
  final end = start + length;
  if (length < 4 || b.u16(start, true) != 0xFFD8) return null;
  var at = start + 2;
  for (var parts = 0; parts < 200 && at + 4 <= end; parts++) {
    if (b.u8(at) != 0xFF) return null;
    final mark = b.u8(at + 1);
    if (mark == 0xFF) {
      at++; // A filler byte.
      continue;
    }
    if (mark == 0xDA || mark == 0xD9) return null;
    final size = b.u16(at + 2, true);
    if (mark >= 0xC0 && mark <= 0xC2) {
      final h = b.u16(at + 5, true), w = b.u16(at + 7, true);
      exif?.pictureAt = at;
      return w == 0 || h == 0 ? null : (w, h);
    }
    if (mark == 0xC3 || (mark >= 0xC5 && mark <= 0xCF && mark != 0xC8 && mark != 0xCC)) {
      return null;
    }
    if (mark == 0xE1 && exif != null && size > 16) {
      if (b.u32(at + 4, true) == 0x45786966) {
        try {
          _Tiff.at(b, at + 10)?.walk(exif, null);
        } on _Outside {
          // A damaged camera note: the picture itself may be fine.
        }
      }
    }
    at += 2 + size;
  }
  return null;
}

class _Exif {
  int? orientation;
  String? camera, taken, part;

  /// Where the main picture of the JPEG starts.
  int pictureAt = 0;

  String? get takenText {
    final t = taken;
    if (t == null || !RegExp(r'[1-9]').hasMatch(t)) return null;
    return part == null || part!.isEmpty ? t : '$t.$part';
  }
}

/// Where a TIFF file says pictures are.
class _Pictures {
  final List<(int, int)> places = [];
  int width = 0, height = 0;

  /// The last byte any picture (also the RAW data) should reach.
  int end = 0;
}

class _Tiff {
  _Tiff(this.b, this.base, this.big);
  final _Bytes b;

  /// Offsets in the file count from here.
  final int base;

  /// Big-endian.
  final bool big;
  final Set<int> _seen = {};

  static _Tiff? at(_Bytes b, int base) {
    final order = b.u16(base, true);
    if (order != 0x4949 && order != 0x4D4D) return null;
    final big = order == 0x4D4D;
    return b.u16(base + 2, big) == 42 ? _Tiff(b, base, big) : null;
  }

  void walk(_Exif exif, _Pictures? pictures) {
    var at = b.u32(base + 4, big);
    for (var i = 0; i < 8 && at != 0; i++) {
      at = _list(at, exif, pictures, top: i == 0);
      // A JPEG's second list is only its thumbnail.
      if (pictures == null) break;
    }
  }

  /// Reads the list of entries at [offset]; returns where the next one is.
  int _list(int offset, _Exif exif, _Pictures? pictures,
      {bool top = false, int depth = 0}) {
    if (depth > 4 || !_seen.add(offset)) return 0;
    final start = base + offset;
    final count = b.u16(start, big);
    if (count == 0 || count > 1000) return 0;
    int? jpegAt, jpegLength;
    var compression = 0, type = 0, width = 0, height = 0;
    var strips = const <int>[], stripSizes = const <int>[];
    final inside = <int>[];
    for (var i = 0; i < count; i++) {
      final e = start + 2 + i * 12;
      final tag = b.u16(e, big);
      switch (tag) {
        case 0x00FE:
          type = _int(e);
        case 0x0100:
          width = _int(e);
        case 0x0101:
          height = _int(e);
        case 0x0103:
          compression = _int(e);
        case 0x0110:
          exif.camera ??= _text(e);
        case 0x0111:
          strips = _ints(e);
        case 0x0112:
          if (top) {
            final v = _int(e);
            if (v >= 1 && v <= 8) exif.orientation ??= v;
          }
        case 0x0117:
          stripSizes = _ints(e);
        case 0x014A:
          if (pictures != null) inside.addAll(_ints(e).take(8));
        case 0x0201:
          jpegAt = _int(e);
        case 0x0202:
          jpegLength = _int(e);
        case 0x8769:
          inside.add(_int(e));
        case 0x9003:
          exif.taken ??= _text(e);
        case 0x9291:
          exif.part ??= _text(e);
        case 0x927C:
          if (pictures != null) _makerNote(e, pictures);
      }
    }
    if (pictures != null) {
      if (jpegAt != null && jpegLength != null) {
        pictures.places.add((base + jpegAt, jpegLength));
        pictures.end = math.max(pictures.end, base + jpegAt + jpegLength);
      }
      if (strips.isNotEmpty && strips.length == stripSizes.length) {
        for (var i = 0; i < strips.length; i++) {
          pictures.end =
              math.max(pictures.end, base + strips[i] + stripSizes[i]);
        }
        if (strips.length == 1 && (compression == 6 || compression == 7)) {
          pictures.places.add((base + strips[0], stripSizes[0]));
        }
        // The RAW picture itself.
        if (type == 0 && width > pictures.width) {
          pictures
            ..width = width
            ..height = height;
        }
      }
    }
    final next = b.u32(start + 2 + count * 12, big);
    for (final o in inside) {
      if (o != 0) _list(o, exif, pictures, depth: depth + 1);
    }
    return next;
  }

  /// Nikon's maker note: "Nikon", a version, then a TIFF of its own whose
  /// entry 0x11 leads to a preview picture. The oldest cameras (D1X) have
  /// just the list, counted like the rest of the file.
  void _makerNote(int entry, _Pictures pictures) {
    try {
      final at = base + b.u32(entry + 8, big);
      final named = b.u32(at, true) == 0x4E696B6F;
      if (named && b.u8(at + 6) != 2) return;
      final own = named ? _Tiff.at(b, at + 10) : this;
      if (own == null) return;
      final list = named ? own.base + b.u32(own.base + 4, own.big) : at;
      final count = b.u16(list, own.big);
      if (count > 1000) return;
      for (var i = 0; i < count; i++) {
        final e = list + 2 + i * 12;
        if (b.u16(e, own.big) != 0x0011) continue;
        own._list(b.u32(e + 8, own.big), _Exif(), pictures);
        return;
      }
    } on _Outside {
      // Without this preview the other ones are still there.
    }
  }

  static const _sizes = [0, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8, 4];

  int _int(int e) => _ints(e).firstOrNull ?? 0;

  List<int> _ints(int e) {
    final type = b.u16(e + 2, big);
    final n = b.u32(e + 4, big);
    if (type >= _sizes.length || n == 0 || n > 100000) return const [];
    final size = _sizes[type];
    final at = size * n <= 4 ? e + 8 : base + b.u32(e + 8, big);
    return [
      for (var i = 0; i < n; i++)
        switch (size) {
          1 => b.u8(at + i),
          2 => b.u16(at + i * 2, big),
          4 => b.u32(at + i * 4, big),
          _ => 0,
        },
    ];
  }

  String? _text(int e) {
    if (b.u16(e + 2, big) != 2) return null;
    final n = b.u32(e + 4, big);
    if (n == 0 || n > 200) return null;
    final at = n <= 4 ? e + 8 : base + b.u32(e + 8, big);
    final text = latin1.decode(b.read(at, n));
    final end = text.indexOf('\u0000');
    return (end < 0 ? text : text.substring(0, end)).trim();
  }
}

/// Something points outside the file.
class _Outside implements Exception {
  const _Outside();
}

/// Reads a file in blocks and refuses to go outside it.
class _Bytes {
  _Bytes(RandomAccessFile file, this.length) : _file = file;
  _Bytes.memory(Uint8List bytes)
      : _file = null,
        length = bytes.length {
    _blocks[0] = bytes;
  }

  static const _block = 64 * 1024;
  final RandomAccessFile? _file;
  final int length;
  final Map<int, Uint8List> _blocks = {};

  int u8(int at) {
    if (at < 0 || at >= length) throw const _Outside();
    if (_file == null) return _blocks[0]![at];
    final n = at ~/ _block;
    var block = _blocks[n];
    if (block == null) {
      _file.setPositionSync(n * _block);
      block = _blocks[n] = _file.readSync(_block);
    }
    final i = at - n * _block;
    // The file became shorter while it was read.
    if (i >= block.length) throw const _Outside();
    return block[i];
  }

  int u16(int at, bool big) {
    final a = u8(at), b = u8(at + 1);
    return big ? a << 8 | b : b << 8 | a;
  }

  int u32(int at, bool big) {
    final a = u16(at, big), b = u16(at + 2, big);
    return big ? a << 16 | b : b << 16 | a;
  }

  Uint8List read(int at, int n) {
    if (at < 0 || n < 0 || at + n > length) throw const _Outside();
    if (_file == null) return Uint8List.sublistView(_blocks[0]!, at, at + n);
    _file.setPositionSync(at);
    return _file.readSync(n);
  }
}

String _fingerprint(_Bytes b) {
  const piece = 64 * 1024;
  final out = BytesBuilder(copy: false)..add(utf8.encode('${b.length}|'));
  if (b.length <= piece * 3) {
    out.add(b.read(0, b.length));
  } else {
    out
      ..add(b.read(0, piece))
      ..add(b.read(b.length ~/ 2 - piece ~/ 2, piece))
      ..add(b.read(b.length - piece, piece));
  }
  return sha256.convert(out.takeBytes()).toString();
}
