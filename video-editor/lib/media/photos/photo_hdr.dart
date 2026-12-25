// One photo out of several of the same scene, darker and brighter ones
// (HDR). The engine puts them together (PhotoEngine.together); here is what
// the Photos page and the Claude helper share. Pure Dart.

import '../../core/photos/photo_edit.dart';
import '../../core/photos/photo_library.dart';
import '../../core/photos/photo_scan.dart';
import 'photo_engine.dart';
import 'photo_save.dart';

/// What an HDR photo starts with: its dark parts brighter, its bright parts
/// calmer. Without it, it looks like the middle one of its photos.
PhotoEdit hdrStart() => PhotoEdit.none
    .withValue(PhotoAdjust.shadows, 40)
    .withValue(PhotoAdjust.highlights, -50)
    .withValue(PhotoAdjust.contrast, 15)
    .withValue(PhotoAdjust.saturation, 10)
    .withLook(PhotoEngine.look);

/// Every photo has a file of this kind.
bool allHave(List<Photo> photos, PhotoKind kind) =>
    photos.every((f) => (kind == PhotoKind.raw ? f.raw : f.jpeg) != null);

/// [photos] together, from their RAW files or from what the camera finished.
PhotoToSave hdrOf(List<Photo> photos, PhotoEdit edit, {required bool raw}) {
  final files = [for (final f in photos) (raw ? f.raw : f.jpeg ?? f.raw)!];
  return PhotoToSave(PhotoEngine.together(files), edit,
      from: files, ownName: '${photos.first.title}-HDR');
}
