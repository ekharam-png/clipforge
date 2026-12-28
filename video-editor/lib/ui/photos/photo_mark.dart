import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../../media/photos/photo_engine.dart' show PhotoMark;

/// Longest name on a saved copy.
const int kPhotoMarkLength = 60;

/// [text] as the engine puts it into the corner of a saved photo; null when
/// there is nothing to put there.
Future<PhotoMark?> drawPhotoMark(String text) async {
  if (text.trim().isEmpty) return null;
  final letters = TextPainter(
    text: TextSpan(
      text: text.trim(),
      style: const TextStyle(
          fontSize: 160, color: Color(0xFFFFFFFF), fontWeight: FontWeight.w600),
    ),
    textDirection: TextDirection.ltr,
    maxLines: 1,
  )..layout(maxWidth: 12000);
  final width = letters.width.ceil(), height = letters.height.ceil();
  if (width == 0 || height == 0) return null;
  final recorder = ui.PictureRecorder();
  letters.paint(Canvas(recorder), Offset.zero);
  letters.dispose();
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  final data = await image.toByteData();
  image.dispose();
  if (data == null) return null;
  final pixels = data.buffer.asUint8List();
  final cover = Uint8List(width * height);
  for (var i = 0; i < cover.length; i++) {
    cover[i] = pixels[i * 4 + 3];
  }
  return PhotoMark(cover, width, height);
}
