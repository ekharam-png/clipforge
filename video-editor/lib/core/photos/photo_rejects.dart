// "Move rejected photos to the Recycle Bin": which files that is, and the
// checks before anything moves. Pure Dart; the moving itself is in
// lib/media/photos/recycle_bin.dart.

import 'dart:io';

import 'package:path/path.dart' as p;

import 'photo_library.dart';
import 'photo_scan.dart';

/// What the user chose in the question.
enum RejectFiles { both, rawOnly, jpegOnly }

/// What happened to one file.
class RecycleResult {
  const RecycleResult(this.path, {required this.moved, this.why, this.now});
  final String path;

  /// It is in the Recycle Bin (Trash) now. False: it is still where it was.
  final bool moved;

  /// Why it was not moved.
  final String? why;

  /// Where it is now, when the system says so (Mac).
  final String? now;
}

/// The system's Recycle Bin (Trash). Implementations must never delete a
/// file for good.
abstract class RecycleBin {
  /// "Recycle Bin" or "Trash".
  String get name;

  /// Why files in [dir] cannot go to the Recycle Bin (its drive has none);
  /// null when they can. Changes nothing.
  Future<String?> refusal(String dir);

  /// Moves [paths] to the Recycle Bin; one result for each.
  Future<List<RecycleResult>> move(List<String> paths);
}

/// The files of [rejected] that [choice] covers.
List<PhotoFile> filesToRecycle(List<Photo> rejected, RejectFiles choice) => [
      for (final photo in rejected)
        for (final f in photo.files)
          if (choice == RejectFiles.both ||
              (choice == RejectFiles.rawOnly) == (f.kind == PhotoKind.raw))
            f,
    ];

/// Moves [files] to [bin]. When the drive of any of them has no Recycle
/// Bin nothing at all is moved. A file that changed since the folder was
/// read stays where it is: it may not be the photo that was rejected.
Future<List<RecycleResult>> recyclePhotos(
    List<PhotoFile> files, RecycleBin bin) async {
  final dirs = {for (final f in files) p.dirname(f.path)};
  for (final dir in dirs) {
    final why = await bin.refusal(dir);
    if (why != null) {
      return [for (final f in files) RecycleResult(f.path, moved: false, why: why)];
    }
  }
  final out = <RecycleResult>[];
  final go = <String>[];
  for (final f in files) {
    final stat = FileStat.statSync(f.path);
    if (stat.type != FileSystemEntityType.file) {
      out.add(RecycleResult(f.path,
          moved: false, why: 'It is not in the folder any more.'));
    } else if (stat.size != f.size ||
        stat.modified.millisecondsSinceEpoch != f.modifiedMs) {
      out.add(RecycleResult(f.path,
          moved: false, why: 'It changed since the folder was opened.'));
    } else {
      go.add(f.path);
    }
  }
  if (go.isNotEmpty) out.addAll(await bin.move(go));
  return out;
}
