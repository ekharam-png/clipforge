// Made-up photos for the tests: drawn pictures (no real photo, no person)
// wrapped the way a camera does it. The real NEF files of the sample set
// are in photo_samples.dart.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clipforge/core/photos/photo_library.dart';
import 'package:clipforge/core/photos/photo_rejects.dart';
import 'package:clipforge/core/photos/photo_scan.dart';
import 'package:clipforge/media/photos/photo_info.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// The tests of the real app do not run in the repository's folder.
final String _repo = switch (Platform.environment['CLIPFORGE_SRC']) {
  null || '' => '',
  final dir => '$dir/',
};

/// 2400 x 1600.
final Uint8List drawnBig =
    File('${_repo}test/photos/fixtures/drawn_big.jpg').readAsBytesSync();

/// 600 x 400.
final Uint8List drawnSmall =
    File('${_repo}test/photos/fixtures/drawn_small.jpg').readAsBytesSync();

/// Builds a little- or big-endian TIFF piece by piece.
class TiffMaker {
  TiffMaker({this.big = false});
  final bool big;
  Endian get _e => big ? Endian.big : Endian.little;

  Uint8List u16(int v) =>
      Uint8List(2)..buffer.asByteData().setUint16(0, v, _e);
  Uint8List u32(int v) =>
      Uint8List(4)..buffer.asByteData().setUint32(0, v, _e);

  /// One list; [entries]: (tag, type, count, 4 bytes of value).
  Uint8List list(List<(int, int, int, Uint8List)> entries) {
    final out = BytesBuilder()..add(u16(entries.length));
    for (final (tag, type, n, value) in entries) {
      out
        ..add(u16(tag))
        ..add(u16(type))
        ..add(u32(n))
        ..add(value)
        ..add(Uint8List(4 - value.length));
    }
    out.add(u32(0));
    return out.toBytes();
  }

  Uint8List header(int first) => (BytesBuilder()
        ..add(big ? [0x4D, 0x4D] : [0x49, 0x49])
        ..add(u16(42))
        ..add(u32(first)))
      .toBytes();
}

/// A JPEG with a camera note: which way is up, when it was taken, and a
/// [note] that makes this file different from every other.
Uint8List jpegPhoto(String note,
    {Uint8List? picture, int orientation = 1, String? taken}) {
  final t = TiffMaker(big: true);
  final body = BytesBuilder();
  // List at 8 (2 entries: 30 bytes), the photo's list at 38 (18), text at 56.
  body
    ..add(t.header(8))
    ..add(t.list([
      (0x0112, 3, 1, t.u16(orientation)),
      (0x8769, 4, 1, t.u32(38)),
    ]))
    ..add(t.list([
      (0x9003, 2, 20, t.u32(56)),
    ]))
    ..add(latin1.encode((taken ?? '').padRight(20, '\u0000')));
  final exif = [...latin1.encode('Exif'), 0, 0, ...body.toBytes()];
  final text = utf8.encode(note);
  final jpeg = picture ?? drawnBig;
  return (BytesBuilder()
        ..add([0xFF, 0xD8, 0xFF, 0xE1])
        ..add(t.u16(exif.length + 2))
        ..add(exif)
        ..add([0xFF, 0xFE])
        ..add(t.u16(text.length + 2))
        ..add(text)
        ..add(jpeg.sublist(2)))
      .toBytes();
}

/// A file built like a NEF: a small list first, and the camera's JPEG
/// ([picture]; null: none) in a list of its own.
Uint8List nefPhoto(String note,
    {Uint8List? picture, bool noPicture = false, int orientation = 1, bool big = false}) {
  final t = TiffMaker(big: big);
  final jpeg = noPicture ? Uint8List(0) : picture ?? drawnBig;
  final text = utf8.encode(note.padRight(200));
  const first = 8, second = 8 + 30, textAt = 8 + 30 + 30;
  final jpegAt = textAt + text.length;
  return (BytesBuilder()
        ..add(t.header(first))
        ..add(t.list([
          (0x0112, 3, 1, t.u16(orientation)),
          (0x014A, 4, 1, t.u32(second)),
        ]))
        ..add(noPicture
            ? t.list([(0x00FE, 4, 1, t.u32(1)), (0x0100, 4, 1, t.u32(1))])
            : t.list([
                (0x0201, 4, 1, t.u32(jpegAt)),
                (0x0202, 4, 1, t.u32(jpeg.length)),
              ]))
        ..add(text)
        ..add(jpeg)
        // Stands for the RAW data.
        ..add(Uint8List(5000)))
      .toBytes();
}

File put(String dir, String name, List<int> bytes) =>
    File(p.join(dir, name))
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(bytes);

/// A folder of [pairs] made-up pairs DSC_0001.NEF + DSC_0001.JPG, ...
void putPairs(String dir, int pairs) {
  for (var i = 1; i <= pairs; i++) {
    final n = 'DSC_${'$i'.padLeft(4, '0')}';
    put(dir, '$n.NEF', nefPhoto('raw $dir $i'));
    put(dir, '$n.JPG', jpegPhoto('jpeg $dir $i'));
  }
}

/// Scans [dir] and reads every file, as the app does after opening it.
List<Photo> scanAndRead(String dir, {bool subfolders = false}) {
  final photos = scanPhotos(dir, subfolders: subfolders).photos;
  for (final photo in photos) {
    for (final f in photo.files) {
      final info = readPhotoInfo(f.path, f.kind);
      f
        ..print = info.print
        ..taken = info.taken;
    }
  }
  return photos;
}

/// SHA-256, size and changed time of every file under [dir], and the list
/// of files itself: nothing may be changed, added or removed.
Map<String, String> sealOf(String dir) {
  final out = <String, String>{};
  for (final e in Directory(dir).listSync(recursive: true, followLinks: false)) {
    final path = p.relative(e.path, from: dir);
    if (e is! File) {
      out[path] = 'folder';
      continue;
    }
    final stat = e.statSync();
    out[path] = '${sha256.convert(e.readAsBytesSync())} ${stat.size} '
        '${stat.modified.toUtc().toIso8601String()}';
  }
  return out;
}

/// A Recycle Bin that is a folder (for tests about what gets moved).
class FolderBin implements RecycleBin {
  FolderBin(this.dir);
  final String dir;
  final List<String> asked = [];

  /// Set: the drive has no Recycle Bin.
  String? refuse;

  @override
  String get name => 'Recycle Bin';
  @override
  Future<String?> refusal(String dir) async => refuse;
  @override
  Future<List<RecycleResult>> move(List<String> paths) async {
    asked.addAll(paths);
    return [
      for (final (i, path) in paths.indexed)
        () {
          Directory(dir).createSync(recursive: true);
          final now = p.join(dir, '${asked.length}_${i}_${p.basename(path)}');
          File(path).renameSync(now);
          return RecycleResult(path, moved: true, now: now);
        }(),
    ];
  }
}

PhotoMarks stars(int n) => PhotoMarks(stars: n);

/// The `dart` program of the Flutter that runs the tests.
String dartProgram() {
  final exe = Platform.isWindows ? 'dart.exe' : 'dart';
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root != null) {
    return p.join(root, 'bin', 'cache', 'dart-sdk', 'bin', exe);
  }
  var dir = File(Platform.resolvedExecutable).parent;
  while (dir.parent.path != dir.path) {
    final f = File(p.join(dir.path, 'dart-sdk', 'bin', exe));
    if (f.existsSync()) return f.path;
    dir = dir.parent;
  }
  return exe;
}
