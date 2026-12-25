// The look of a photo on a video clip: the four settings of a clip come as
// close as they can, and the matrix they are found with is the preview's.

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:clipforge/core/model/project.dart';
import 'package:clipforge/core/photos/look_match.dart';
import 'package:clipforge/core/photos/photo_edit.dart';
import 'package:clipforge/media/photos/photo_engine.dart';
import 'package:clipforge/media/photos/photo_look.dart';
import 'package:clipforge/ui/playback/look.dart';
import 'package:flutter_test/flutter_test.dart';

import 'photo_engine_test.dart' show photoFile;
import 'photo_support.dart';

Uint8List _through(ClipLook look, Uint8List rgba) {
  final m = look.matrix, out = Uint8List(rgba.length);
  for (var i = 0; i < rgba.length; i += 4) {
    for (var c = 0; c < 3; c++) {
      out[i + c] = (m[c * 4] * rgba[i] + m[c * 4 + 1] * rgba[i + 1] +
              m[c * 4 + 2] * rgba[i + 2] + m[c * 4 + 3] * 255)
          .round().clamp(0, 255);
    }
    out[i + 3] = 255;
  }
  return out;
}

double _apart(Uint8List a, Uint8List b) {
  var sum = 0.0;
  for (var i = 0; i < a.length; i++) {
    sum += (a[i] - b[i]).abs();
  }
  return sum / (a.length * 3 / 4);
}

void main() {
  test('the matrix is the one the preview uses', () {
    const look = ClipLook(.3, -.2, .4, .5);
    final clip = const Clip(
        id: 'c', type: ClipType.video, path: 'a.mp4', sourceDurationMs: 1,
        inMs: 0, outMs: 1, width: 1920, height: 1080)
        .copyWith(brightness: .3, contrast: -.2, saturation: .4, warmth: .5);
    final preview = clipColorMatrix(clip), own = look.matrix;
    for (var row = 0; row < 3; row++) {
      for (var c = 0; c < 3; c++) {
        expect(own[row * 4 + c], closeTo(preview[row * 5 + c], 1e-9));
      }
      expect(own[row * 4 + 3] * 255, closeTo(preview[row * 5 + 4], 1e-6));
    }
  });

  test('settings are found again from the pictures alone', () {
    final r = Random(1);
    final before = Uint8List.fromList(
        [for (var i = 0; i < 8000; i++) i % 4 == 3 ? 255 : 40 + r.nextInt(160)]);
    for (final look in const [
      ClipLook(.2, .1, .3, 0), ClipLook(-.1, -.2, 0, .4), ClipLook(0, 0, -1, 0), //
    ]) {
      final found = matchLook(before, _through(look, before));
      expect(found.brightness, closeTo(look.brightness, .02));
      expect(found.contrast, closeTo(look.contrast, .03));
      expect(found.saturation, closeTo(look.saturation, .03));
      expect(found.warmth, closeTo(look.warmth, .03));
    }
    expect(matchLook(before, before).isNone, isTrue);
  });

  test('real edits: the clip comes much closer to the photo than it was',
      () async {
    final tmp = Directory.systemTemp.createTempSync('cf look ');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final file = photoFile(put(tmp.path, 'a.jpg', jpegPhoto('a')));
    final engine = PhotoEngine();
    addTearDown(engine.close);
    for (final (edit, sure) in [
      (PhotoEdit.none.withValue(PhotoAdjust.exposure, .7), (ClipLook l) => l.brightness > 0),
      (PhotoEdit.none.withValue(PhotoAdjust.saturation, -100), (ClipLook l) => l.saturation < -.9),
      (PhotoEdit.none.withValue(PhotoAdjust.temperature, 60), (ClipLook l) => l.warmth > .1),
      (PhotoEdit.none.withValue(PhotoAdjust.shadows, 50).withValue(PhotoAdjust.saturation, 20),
        (ClipLook l) => !l.isNone),
    ]) {
      final look = await lookOfPhoto(engine, file, edit);
      Future<Uint8List> draw(PhotoEdit e) async =>
          (await engine.draw(file, e, side: 400, width: 200, height: 200)).pixels;
      final before = await draw(PhotoEdit.none), after = await draw(edit);
      final was = _apart(before, after), now = _apart(_through(look, before), after);
      printOnFailure('$edit: ${look.matrix} was $was now $now');
      expect(sure(look), isTrue, reason: '$edit');
      expect(now, lessThan(was * .7), reason: '$edit was $was');
    }
    // A crop alone is no look.
    final crop = PhotoEdit.none.withFrame(angle: 0, crop: const CropBox(0, 0, .5, .5));
    expect((await lookOfPhoto(engine, file, crop)).isNone, isTrue);
  });
}
