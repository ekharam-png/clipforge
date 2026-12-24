// The small pictures of the Photos page on disk, in a folder of the app's
// own that can be emptied at any time. Pure Dart.

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../core/photos/photo_scan.dart';

/// The small pictures may take this much room; the ones made longest ago
/// go first.
const int kPhotoCacheBytes = 300 * 1024 * 1024;

class PhotoCache {
  PhotoCache(this.dir, {this.maxBytes = kPhotoCacheBytes});
  final String dir;
  final int maxBytes;
  int _counter = 0;

  /// Where the small picture of [file] is, or would be; [edit]: how it was
  /// edited (PhotoEdit.key). The name says nothing about the photo.
  String pathFor(PhotoFile file, int side, {String edit = ''}) => p.join(
      dir,
      '${sha1.convert(utf8.encode('1|$side|${file.stamp}$edit'))}.pic');

  Future<bool> has(String path) => File(path).exists();

  Future<void> put(String path, Uint8List bytes) async {
    await Directory(dir).create(recursive: true);
    final tmp = File('$path.${pid}_${_counter++}.tmp');
    try {
      await tmp.writeAsBytes(bytes);
      await tmp.rename(path);
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      rethrow;
    }
  }

  Future<int> size() => _inBackground(dir, null);

  /// Removes every small picture. They are made again when needed.
  Future<void> empty() => _inBackground(dir, 0);

  /// Removes the oldest ones until the rest fits in [maxBytes].
  Future<void> tidy() => _inBackground(dir, maxBytes);
}

Future<int> _inBackground(String dir, int? keep) =>
    Isolate.run(() => _tidy(dir, keep));

/// Only touches files this class makes: "<40 hex digits>.pic[….tmp]".
final RegExp _ours = RegExp(r'^[0-9a-f]{40}\.pic(\.\d+_\d+\.tmp)?$');

int _tidy(String dir, int? keep) {
  final files = <(File, FileStat)>[];
  try {
    for (final e in Directory(dir).listSync(followLinks: false)) {
      if (e is File && _ours.hasMatch(p.basename(e.path))) {
        files.add((e, e.statSync()));
      }
    }
  } on FileSystemException {
    return 0;
  }
  var total = files.fold(0, (n, f) => n + f.$2.size);
  if (keep == null) return total;
  files.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
  for (final (file, stat) in files) {
    if (total <= keep && keep > 0) break;
    try {
      file.deleteSync();
      total -= stat.size;
    } on FileSystemException {
      // In use: next time.
    }
  }
  return total;
}
