// Finds the photos in a folder and puts a RAW and a JPEG with the same
// name together. Only lists the folder: no photo is opened. Pure Dart.

import 'dart:io';

import 'package:path/path.dart' as p;

import 'photo_library.dart';

const Set<String> kRawExtensions = {'.nef'};
const Set<String> kJpegExtensions = {'.jpg', '.jpeg'};

/// By its name, a photo the Photos page can open.
bool isJpegOrRaw(String path) {
  final end = p.extension(path).toLowerCase();
  return kJpegExtensions.contains(end) || kRawExtensions.contains(end);
}

PhotoKind? photoKindOf(String name) {
  final ext = p.extension(name).toLowerCase();
  if (kRawExtensions.contains(ext)) return PhotoKind.raw;
  if (kJpegExtensions.contains(ext)) return PhotoKind.jpeg;
  return null;
}

/// One photo file as the folder lists it.
class PhotoFile {
  PhotoFile({
    required this.path,
    required this.kind,
    required this.size,
    required this.modifiedMs,
    this.print,
    this.taken,
  });

  final String path;
  final PhotoKind kind;
  final int size;
  final int modifiedMs;

  /// Filled in once the file was read (photo_reader.dart).
  String? print;
  String? taken;

  String get name => p.basename(path);

  /// Changes when the file does; the key of everything made from it.
  String get stamp => '$path|$size|$modifiedMs';

  FileMark get mark => FileMark(
      name: name, size: size, modifiedMs: modifiedMs, print: print, taken: taken);

  /// Looks at the folder again (the file is not opened): why this is not
  /// the file that was listed any more; null when it is.
  String? get gone => _goneBy(FileStat.statSync(path));
  Future<String?> findGone() async => _goneBy(await FileStat.stat(path));

  String? _goneBy(FileStat now) => now.type != FileSystemEntityType.file
      ? 'It is not in the folder any more.'
      : now.size != size || now.modified.millisecondsSinceEpoch != modifiedMs
          ? 'It changed since the folder was opened.'
          : null;
}

/// One photo: a RAW file, a JPEG file, or both with one set of marks.
class Photo {
  Photo({required this.dir, required this.key, this.raw, this.jpeg})
      : assert(raw != null || jpeg != null);

  final String dir;

  /// What both files share: the name without its ending, in lower case.
  final String key;
  final PhotoFile? raw, jpeg;

  /// Unique in one scan.
  late final String id = '$dir|$key';

  bool get isPair => raw != null && jpeg != null;
  Iterable<PhotoFile> get files => [?raw, ?jpeg];

  /// The file that is shown first: the JPEG is what the camera finished.
  PhotoFile get main => jpeg ?? raw!;

  /// As shown under the picture: "DSC_0001".
  String get title => p.basenameWithoutExtension(main.path);

  Map<PhotoKind, FileMark> get fileMarks =>
      {for (final f in files) f.kind: f.mark};
}

/// What [scanPhotos] found.
class PhotoScan {
  const PhotoScan(this.photos, {this.unreadableFolders = 0});
  final List<Photo> photos;

  /// Folders inside that could not be opened.
  final int unreadableFolders;
}

/// Lists the photos in [root], sorted by folder and name; with
/// [subfolders] also in the folders inside it. Throws a
/// [FileSystemException] when [root] itself cannot be read.
PhotoScan scanPhotos(String root, {bool subfolders = false}) {
  final photos = <Photo>[];
  var unreadable = 0;

  void scan(String dir, {required bool top}) {
    final List<FileSystemEntity> entries;
    try {
      entries = Directory(dir).listSync(followLinks: false);
    } on FileSystemException {
      if (top) rethrow;
      unreadable++;
      return;
    }
    final files = <PhotoFile>[];
    final inside = <String>[];
    for (final e in entries) {
      final name = p.basename(e.path);
      // ".…" also covers the "._DSC_0001.NEF" shadows Macs leave on cards.
      if (name.startsWith('.') || name.startsWith(r'$')) continue;
      if (e is Directory) {
        if (subfolders) inside.add(e.path);
        continue;
      }
      final kind = photoKindOf(name);
      if (kind == null) continue;
      final stat = FileStat.statSync(e.path);
      if (stat.type != FileSystemEntityType.file) continue;
      files.add(PhotoFile(
          path: e.path,
          kind: kind,
          size: stat.size,
          modifiedMs: stat.modified.millisecondsSinceEpoch));
    }
    photos.addAll(pairPhotos(dir, files));
    inside.sort(compareNames);
    for (final d in inside) {
      scan(d, top: false);
    }
  }

  scan(p.normalize(root), top: true);
  return PhotoScan(photos, unreadableFolders: unreadable);
}

/// Puts the files of one folder together: a RAW and a JPEG with the same
/// name (upper and lower case count as the same) are one photo. A second
/// file of the same kind and name ("A.jpg" and "A.jpeg") is its own photo.
List<Photo> pairPhotos(String dir, List<PhotoFile> files) {
  final sorted = [...files]..sort((a, b) => compareNames(a.name, b.name));
  final raws = <String, PhotoFile>{}, jpegs = <String, PhotoFile>{};
  final photos = <Photo>[];
  final keys = <String>{};
  for (final f in sorted) {
    final key = p.basenameWithoutExtension(f.path).toLowerCase();
    final of = f.kind == PhotoKind.raw ? raws : jpegs;
    if (of.containsKey(key)) {
      photos.add(Photo(
          dir: dir,
          // "=" cannot clash with a plain name's key by accident of dots.
          key: '=${f.name.toLowerCase()}',
          raw: f.kind == PhotoKind.raw ? f : null,
          jpeg: f.kind == PhotoKind.jpeg ? f : null));
    } else {
      of[key] = f;
      keys.add(key);
    }
  }
  for (final key in keys) {
    photos.add(Photo(dir: dir, key: key, raw: raws[key], jpeg: jpegs[key]));
  }
  photos.sort((a, b) => compareNames(a.main.name, b.main.name));
  return photos;
}

final RegExp _parts = RegExp(r'\d+|\D+');

/// Sorts names as people do: "a2" before "a10", whatever the case.
int compareNames(String a, String b) {
  final x = _parts.allMatches(a.toLowerCase()).map((m) => m[0]!).toList();
  final y = _parts.allMatches(b.toLowerCase()).map((m) => m[0]!).toList();
  for (var i = 0; i < x.length && i < y.length; i++) {
    final m = BigInt.tryParse(x[i]), n = BigInt.tryParse(y[i]);
    final c = m != null && n != null ? m.compareTo(n) : x[i].compareTo(y[i]);
    if (c != 0) return c;
  }
  final c = x.length.compareTo(y.length);
  return c != 0 ? c : a.compareTo(b);
}
