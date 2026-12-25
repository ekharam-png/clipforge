// The look of an edited photo for a video clip. Pure Dart.

import '../../core/photos/look_match.dart';
import '../../core/photos/photo_edit.dart';
import '../../core/photos/photo_scan.dart';
import 'photo_engine.dart';

/// What the light and color of [edit] do to [file], as settings of a clip.
/// Crop, parts and spots are of this photo only and do not count.
Future<ClipLook> lookOfPhoto(
    PhotoEngine engine, PhotoFile file, PhotoEdit edit) async {
  final light = PhotoEdit.none.withLightOf(edit);
  if (light.isNone) return const ClipLook(0, 0, 0, 0);
  Future<DrawnPhoto> draw(PhotoEdit e) =>
      engine.draw(file, e, side: 400, width: 200, height: 200);
  final before = await draw(PhotoEdit.none);
  final after = await draw(light);
  return matchLook(before.pixels, after.pixels);
}
