// Which photo a copy in a video was made of, and with which edits:
//   <project>/photos/made-from.json
// so that "Edit in Photos" opens the photo itself again and not the copy.
// It is in the video's own folder, never next to the originals. Pure Dart.

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/photos/photo_edit.dart';
import 'photo_save.dart';

const String kPhotoSourcesFile = 'made-from.json';

/// The photo a copy was made of.
class PhotoSource {
  const PhotoSource(this.path, this.edit);
  final String path;

  /// The edits that are in the copy.
  final PhotoEdit edit;
}

Future<Map<String, Object?>> _read(String dir) async {
  try {
    final json =
        jsonDecode(await File(p.join(dir, kPhotoSourcesFile)).readAsString());
    return (json as Map).cast();
  } catch (_) {
    return {}; // None yet, or damaged: the copies are edited themselves.
  }
}

/// Notes what the copies [made] in [dir] were made of. A photo of several
/// has no file to go back to. Never throws: the video works without it.
Future<void> notePhotoSources(String dir, SavedPhotos made) async {
  try {
    final all = await _read(dir);
    for (final e in made.of.entries) {
      if (e.value.ownName != null) continue;
      all[p.basename(e.key)] = {
        'path': e.value.file.path,
        if (!e.value.edit.isNone) 'edit': e.value.edit.toJson(),
      };
    }
    final file = File(p.join(dir, kPhotoSourcesFile));
    final part = File('${file.path}.part');
    await part.writeAsString(jsonEncode(all), flush: true);
    await part.rename(file.path);
  } catch (_) {}
}

/// What the photo [path] of a video was made of; null when that is not
/// known, or the original is not there now.
Future<PhotoSource?> photoSourceOf(String path) async {
  final j = (await _read(p.dirname(path)))[p.basename(path)];
  if (j is! Map || j['path'] is! String) return null;
  final from = j['path'] as String;
  if (!await File(from).exists()) return null;
  return PhotoSource(from, PhotoEdit.fromJson(j['edit']));
}
