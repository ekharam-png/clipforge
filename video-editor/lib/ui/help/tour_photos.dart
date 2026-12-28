import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

/// The tour of the Photos page looks at a few pictures drawn for it
/// (tool/make_tour_photos.py), in a temporary folder that also has the
/// page's data for as long as the tour lasts: nothing of it ends up between
/// the user's own marks and folders.
const String kTourPhotosFolder = 'Sample photos';
const String _prefix = 'clipforge_photo_tour_';
const int _photos = 4;

final tourPhotosProvider =
    Provider<Future<String> Function()>((ref) => makeTourPhotos);

/// Makes the folder; returns where it is.
Future<String> makeTourPhotos() async {
  final dir = await Directory.systemTemp.createTemp(_prefix);
  final to = Directory(p.join(dir.path, kTourPhotosFolder));
  await to.create();
  for (var i = 1; i <= _photos; i++) {
    final data = await rootBundle.load('assets/tour/photo_$i.jpg');
    await File(p.join(to.path, 'Sample $i.jpg')).writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
  }
  return dir.path;
}

/// Deletes what [makeTourPhotos] made, and nothing else.
Future<void> deleteTourPhotos(String dir) async {
  if (!p.basename(dir).startsWith(_prefix)) return;
  try {
    await Directory(dir).delete(recursive: true);
  } catch (_) {
    // Still in use: the system tidies its temporary folder.
  }
}
