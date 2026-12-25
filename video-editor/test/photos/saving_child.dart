// Run by photo_safety_test.dart as a program of its own, and stopped by
// force while it saves: opens the folder [args 0] with the data in
// [args 1], then marks every photo and saves, again and again. Prints
// "saved <n>" after a save is complete; every photo then has n % 5 + 1
// stars, the keyword "n<n>" and shadows at n % 90 + 1.

import 'dart:io';

import 'package:clipforge/core/photos/photo_edit.dart';
import 'package:clipforge/core/photos/photo_marker.dart';
import 'package:clipforge/core/photos/photo_match.dart';
import 'package:clipforge/core/photos/photo_store.dart';

import 'photo_support.dart';

Future<void> main(List<String> args) async {
  final store = PhotoStore(args[1]);
  final marker = PhotoMarker((await store.load()).data);
  final photos = scanAndRead(args[0]);
  final found = matchPhotos(photos, marker.records);
  final ids = [
    for (final f in photos) marker.ensureRecord(f, known: found.of[f.id]),
  ];
  for (var n = int.parse(args[2]);; n++) {
    marker.change(ids, 'round $n',
        (m) => m
            .withStars(n % 5 + 1)
            .withKeywords({'n$n'})
            .withEdit(m.edit.withValue(PhotoAdjust.shadows, n % 90 + 1)));
    stdout.writeln('saving $n');
    await store.save(marker.data);
    stdout.writeln('saved $n');
    await stdout.flush();
  }
}
