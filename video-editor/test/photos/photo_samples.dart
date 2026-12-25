// The real NEF files the tests use, when they are there. They are never in
// the repository: tool/photos/get_samples.py downloads them (only files
// marked CC0 on raw.pixls.us, pinned by SHA-256) into build/photo-samples
// or $CLIPFORGE_PHOTO_SAMPLES.

import 'dart:io';

import 'package:clipforge/core/photos/photo_library.dart';
import 'package:clipforge/media/photos/photo_info.dart';
import 'package:path/path.dart' as p;

String get samplesDir =>
    Platform.environment['CLIPFORGE_PHOTO_SAMPLES'] ??
    p.join('build', 'photo-samples');

List<File> photoSamples() {
  final dir = Directory(samplesDir);
  if (!dir.existsSync()) return const [];
  return [
    for (final e in dir.listSync())
      if (e is File && p.extension(e.path).toLowerCase() == '.nef') e,
  ]..sort((a, b) => a.path.compareTo(b.path));
}

/// Copies the samples into [dir]; the JPEG half of each pair is the
/// picture inside the NEF. Returns how many pairs.
int putSamples(String dir) {
  final samples = photoSamples();
  if (samples.isEmpty) return 0;
  Directory(dir).createSync(recursive: true);
  for (final f in samples) {
    f.copySync(p.join(dir, p.basename(f.path)));
    final jpeg = jpegOfSample(f);
    if (jpeg != null) {
      File(p.join(dir, '${p.basenameWithoutExtension(f.path)}.JPG'))
          .writeAsBytesSync(jpeg);
    }
  }
  return samples.length;
}

List<int>? jpegOfSample(File nef) => readPicture(
    nef.path, PhotoKind.raw, readPhotoInfo(nef.path, PhotoKind.raw));
