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

/// The sizes a photo can be saved in; the first two are offered.
enum PhotoSize {
  /// What Facebook shows at most; Instagram makes it smaller by itself.
  social('Social media', 'social', side: 2048, quality: 88),
  full('Full size', 'edited', side: 0, quality: 95),

  /// For a video made here: 4K at most, with room to zoom in.
  video('For a video', 'video', side: 3840, quality: 95);

  const PhotoSize(this.label, this.ending,
      {required this.side, required this.quality});
  final String label;

  /// DSC_0001-social.jpg
  final String ending;

  /// The long side at most, in pixels; 0: every pixel.
  final int side;
  final int quality;
}

/// One photo to save. The file of it that is edited; [edit] as it is now.
class PhotoToSave {
  PhotoToSave(this.file, this.edit, {this.ownName, List<PhotoFile>? from})
      : from = from ?? [file];
  final PhotoFile file;

  /// The files on the disk it is made from.
  final List<PhotoFile> from;
  final PhotoEdit edit;

  /// Of a photo that is not one file.
  final String? ownName;

  /// For the user.
  String get name => ownName ?? file.name;

  /// Of the new file, without .jpg. One with a name of its own needs no
  /// "-edited".
  String fileName(PhotoSize size) => ownName != null && size == PhotoSize.full
      ? ownName!
      : '${ownName ?? p.basenameWithoutExtension(file.path)}-${size.ending}';
}

class SavedPhotos {
  /// The new files.
  final List<String> saved = [];

  /// New file -> what it was made of.
  final Map<String, PhotoToSave> of = {};

  /// File name and why, for what could not be saved.
  final List<(String, String)> failed = [];
  bool stopped = false;
}

/// True when one of [photos] is in [dir] or in a folder inside or around it
/// that is open: the new files would be among the originals.
bool isAmongOriginals(String dir, Iterable<PhotoFile> photos) =>
    photos.any((f) => isInFolder(dir, p.dirname(f.path)));

/// Saves [photos] one after the other into [dir], each with [mark] in the
/// corner. [onProgress] gets how many
/// are done and the name of the next; [stop] is asked before each. To stop
/// in the middle of one also close [engine]: nothing of it is written then.
/// A file that is not the one of the list any more is not saved: the edits
/// belong to the photo that was there.
Future<SavedPhotos> savePhotos(
  PhotoEngine engine,
  List<PhotoToSave> photos,
  String dir,
  PhotoSize size, {
  void Function(int done, String name)? onProgress,
  bool Function()? stop,
  PhotoMark? mark,
}) async {
  final result = SavedPhotos();
  for (final (i, photo) in photos.indexed) {
    if (stop?.call() ?? false) {
      result.stopped = true;
      break;
    }
    onProgress?.call(i, photo.name);
    String? gone() => photo.from.map((f) => f.gone).nonNulls.firstOrNull;
    try {
      if (gone() case final why?) throw PhotoEngineError(why);
      final bytes = await engine.jpeg(photo.file, photo.edit,
          side: size.side, quality: size.quality, mark: mark);
      if (stop?.call() ?? false) {
        result.stopped = true;
        break;
      }
      // Read while it was being replaced?
      if (gone() case final why?) throw PhotoEngineError(why);
      final file = await writeNewFile(dir, photo.fileName(size), bytes);
      result.saved.add(file);
      result.of[file] = photo;
    } on PhotoEngineError catch (e) {
      if (stop?.call() ?? false) {
        result.stopped = true;
        break;
      }
      result.failed.add((photo.name, e.message));
    } on FileSystemException catch (e) {
      result.failed.add((
        photo.name,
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
  /// Makes the first of the names that is free; nothing that is there
  /// already is ever opened.
  Future<File> make(String Function(int n) nameOf) async {
    for (var n = 1;; n++) {
      final file = File(p.join(dir, nameOf(n)));
      try {
        return await file.create(exclusive: true);
      } on FileSystemException {
        final taken = await FileSystemEntity.type(file.path) !=
            FileSystemEntityType.notFound;
        if (!taken || n > 10000) rethrow;
      }
    }
  }

  final part = await make((n) => '$name.$n.part');
  File? file;
  try {
    await part.writeAsBytes(bytes, flush: true);
    file = await make((n) => n == 1 ? '$name.jpg' : '$name ($n).jpg');
    await part.rename(file.path);
    return file.path;
  } catch (_) {
    for (final f in [part, ?file]) {
      try {
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    rethrow;
  }
}
