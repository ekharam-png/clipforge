// The real NEF files (tool/photos/get_samples.py): what picture the camera
// put inside, as found on 24 December 2026 and checked with exiftool.

import 'dart:io';

import 'package:clipforge/core/photos/photo_library.dart';
import 'package:clipforge/core/photos/photo_edit.dart';
import 'package:clipforge/core/photos/photo_scan.dart';
import 'package:clipforge/media/photos/photo_engine.dart';
import 'package:clipforge/media/photos/photo_info.dart';
import 'package:clipforge/ui/photos/photo_pictures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'photo_samples.dart';
import 'photo_support.dart';

PhotoFile _file(String path, PhotoKind kind) {
  final f = File(path);
  return PhotoFile(
      path: path,
      kind: kind,
      size: f.lengthSync(),
      modifiedMs: f.lastModifiedSync().millisecondsSinceEpoch);
}

double _mean(DrawnPhoto d) {
  var sum = 0;
  for (var i = 0; i < d.pixels.length; i += 4) {
    sum += d.pixels[i + 1];
  }
  return sum * 4 / d.pixels.length;
}

void main() {
  final samples = photoSamples();

  test('real NEF files: the size of the picture inside', () async {
    final sizes = <String, (int, int)>{};
    for (final f in samples) {
      final name = p.basenameWithoutExtension(f.path);
      final info = readPhotoInfo(f.path, PhotoKind.raw);
      sizes[name] = (info.best?.width ?? 0, info.best?.height ?? 0);
      // ignore: avoid_print
      print('$name (${info.camera}): RAW ${info.width} x ${info.height}, '
          'inside ${[for (final j in info.pictures) '${j.width} x ${j.height}'].join(', ')}'
          ', way ${info.orientation}, taken ${info.taken}, ${info.problem?.name}');
      expect(info.taken, isNotNull, reason: name);
      // It says so when the picture is too small to judge a photo by.
      expect(info.problem,
          info.best!.longSide < kSmallPreviewSide
              ? PhotoProblem.smallPicture
              : null,
          reason: name);
      // And it opens.
      final image = await decodePhoto(readPicture(f.path, PhotoKind.raw, info)!, 0);
      expect({image.width, image.height},
          {info.best!.width, info.best!.height}, reason: name);
      image.dispose();
      final out = Platform.environment['PHOTOS_SAMPLES_OUT'];
      if (out != null) {
        File(p.join(out, '$name.jpg'))
            .writeAsBytesSync(readPicture(f.path, PhotoKind.raw, info)!);
      }
    }
    expect(sizes, hasLength(greaterThanOrEqualTo(12)));
  }, skip: samples.isEmpty ? 'the sample photos are not here' : false,
      timeout: const Timeout(Duration(minutes: 3)));

  test('real NEF files edited: they start close to the picture of the camera, '
      'and the files stay as they are', () async {
    final engine = PhotoEngine();
    addTearDown(engine.close);
    final seal = sealOf(samplesDir);
    final tmp = Directory.systemTemp.createTempSync('cf raw ');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final cannot = <String>[];
    var close = 0;
    for (final f in samples) {
      final name = p.basenameWithoutExtension(f.path);
      final raw = _file(f.path, PhotoKind.raw);
      Future<DrawnPhoto> draw(PhotoFile file, PhotoEdit e) =>
          engine.draw(file, e, side: 1024, width: 600, height: 600);
      final DrawnPhoto plain;
      try {
        final size = await engine.rawFrame(raw);
        plain = await draw(raw, PhotoEdit.none);
        expect(plain.width / plain.height, closeTo(size.shape, .01), reason: name);
      } on PhotoEngineError catch (e) {
        expect(e.message, contains('cannot edit'));
        cannot.add('$name: ${e.message}');
        continue;
      }
      final brighter = await draw(
          raw, PhotoEdit.none.withValue(PhotoAdjust.shadows, 80));
      expect(_mean(brighter), greaterThan(_mean(plain)), reason: name);
      final inside = File(p.join(tmp.path, '$name.jpg'))
        ..writeAsBytesSync(jpegOfSample(f)!);
      final camera = await draw(_file(inside.path, PhotoKind.jpeg), PhotoEdit.none);
      if ((camera.width, camera.height) != (plain.width, plain.height)) continue;
      var off = 0;
      for (var i = 0; i < plain.pixels.length; i++) {
        off += (plain.pixels[i] - camera.pixels[i]).abs();
      }
      final mean = off / (plain.width * plain.height * 3);
      // ignore: avoid_print
      print('$name: ${mean.toStringAsFixed(1)} of 255 from the camera');
      expect(mean, lessThan(13), reason: name);
      close++;
    }
    expect(close, greaterThanOrEqualTo(6));
    expect(cannot, hasLength(3));
    expect(cannot.where((c) => c.contains('Lossless')), hasLength(2));
    expect(sealOf(samplesDir), seal);
  }, skip: samples.isEmpty || !PhotoEngine.available
          ? 'the sample photos or the engine are not here'
          : false,
      timeout: const Timeout(Duration(minutes: 5)));
}
