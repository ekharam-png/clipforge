// Saves edited photos as new JPEG files into a folder the user chose. An
// existing file is never written over, so an original cannot be hit even
// when the folder is its own. Pure Dart.

import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../core/photos/photo_edit.dart';
import '../../core/photos/photo_library.dart' show isInFolder;
import '../../core/photos/photo_scan.dart';
import 'photo_engine.dart';

/// The two sizes a photo can be saved in.
enum PhotoSize {
  /// What Facebook shows at most; Instagram makes it smaller by itself.
  social('Social media', 'social', side: 2048, quality: 88),
  full('Full size', 'edited', side: 0, quality: 95);

  const PhotoSize(this.label, this.ending,
      {required this.side, required this.quality});
  final String label;

  /// DSC_0001-social.jpg
  final String ending;

  /// The long side at most, in pixels; 0: every pixel.
  final int side;
  final int quality;
}

/// One photo to save. The file is the JPEG; [edit] as it is now.
class PhotoToSave {
  const PhotoToSave(this.file, this.edit);
  final PhotoFile file;
  final PhotoEdit edit;
}

class SavedPhotos {
  /// The new files.
  final List<String> saved = [];

  /// File name and why, for what could not be saved.
  final List<(String, String)> failed = [];
  bool stopped = false;
}

/// True when one of [photos] is in [dir] or in a folder inside or around it
/// that is open: the new files would be among the originals.
bool isAmongOriginals(String dir, Iterable<PhotoFile> photos) =>
    photos.any((f) => isInFolder(dir, p.dirname(f.path)));

/// Saves [photos] one after the other into [dir]. [onProgress] gets how many
/// are done and the name of the next; [stop] is asked before each.
Future<SavedPhotos> savePhotos(
  PhotoEngine engine,
  List<PhotoToSave> photos,
  String dir,
  PhotoSize size, {
  void Function(int done, String name)? onProgress,
  bool Function()? stop,
}) async {
  final result = SavedPhotos();
  for (final (i, photo) in photos.indexed) {
    if (stop?.call() ?? false) {
      result.stopped = true;
      break;
    }
    onProgress?.call(i, photo.file.name);
    try {
      final bytes = await engine.jpeg(photo.file, photo.edit,
          side: size.side, quality: size.quality);
      if (stop?.call() ?? false) {
        result.stopped = true;
        break;
      }
      result.saved.add(await writeNewFile(
          dir,
          '${p.basenameWithoutExtension(photo.file.path)}-${size.ending}',
          bytes));
    } on PhotoEngineError catch (e) {
      result.failed.add((photo.file.name, e.message));
    } on FileSystemException catch (e) {
      result.failed.add((
        photo.file.name,
        'The new file could not be written'
            '${e.osError == null ? '' : ' (${e.osError!.message})'}.'
      ));
    }
  }
  return result;
}

/// Writes [bytes] as [name].jpg, or "[name] (2).jpg" when that exists.
/// Whole or not at all: it gets its name once everything is written.
Future<String> writeNewFile(String dir, String name, Uint8List bytes) async {
  for (var n = 1;; n++) {
    final path = p.join(dir, n == 1 ? '$name.jpg' : '$name ($n).jpg');
    final file = File(path);
    try {
      // Takes the name; fails when anything has it already.
      await file.create(exclusive: true);
    } on FileSystemException {
      if (n < 10000 &&
          await FileSystemEntity.type(path) != FileSystemEntityType.notFound) {
        continue;
      }
      rethrow;
    }
    final part = File('$path.part');
    try {
      await part.writeAsBytes(bytes, flush: true);
      await part.rename(path);
      return path;
    } catch (_) {
      for (final f in [part, file]) {
        try {
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }
}
