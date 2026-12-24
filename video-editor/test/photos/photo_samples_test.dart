// The real NEF files (tool/photos/get_samples.py): what picture the camera
// put inside, as found on 24 December 2026 and checked with exiftool.

import 'dart:io';

import 'package:clipforge/core/photos/photo_library.dart';
import 'package:clipforge/media/photos/photo_info.dart';
import 'package:clipforge/ui/photos/photo_pictures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'photo_samples.dart';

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
}
