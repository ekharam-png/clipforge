// The promises of the Photos page, for EVERY phase from now on:
//   1. the original photos never change, and nothing appears next to them;
//   2. a save that is stopped by force leaves the last good save;
//   3. only what the user said yes to goes to the Recycle Bin.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:clipforge/core/photos/photo_edit.dart';
import 'package:clipforge/core/photos/photo_filter.dart';
import 'package:clipforge/core/photos/photo_library.dart';
import 'package:clipforge/core/photos/photo_marker.dart';
import 'package:clipforge/core/photos/photo_match.dart';
import 'package:clipforge/core/photos/photo_rejects.dart';
import 'package:clipforge/core/photos/photo_scan.dart';
import 'package:clipforge/core/photos/photo_store.dart';
import 'package:clipforge/media/photos/photo_engine.dart';
import 'package:clipforge/media/photos/photo_reader.dart';
import 'package:clipforge/media/photos/photo_save.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'photo_samples.dart';
import 'photo_support.dart';

void main() {
  late Directory tmp;
  late String shoot, data;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('cf photos ');
    shoot = p.join(tmp.path, 'shoot');
    data = p.join(tmp.path, 'data');
    Directory(shoot).createSync();
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  /// Made-up pairs, broken files, and the real samples when they are here.
  void fill() {
    putPairs(shoot, 6);
    put(shoot, 'empty.jpg', []);
    put(shoot, 'cut.NEF', nefPhoto('cut').sublist(0, 9000));
    put(shoot, 'text.jpg', 'no photo'.codeUnits);
    put(p.join(shoot, 'second'), 'DSC_0001.JPG', jpegPhoto('second'));
    putSamples(p.join(shoot, 'samples'));
  }

  test('ORIGINALS: edit, draw, undo and save as new JPEGs: every file stays '
      'exactly as it was', () async {
    fill();
    final seal = sealOf(shoot);
    final to = Directory(p.join(tmp.path, 'new'))..createSync();
    final edit = PhotoEdit.none
        .withValue(PhotoAdjust.shadows, 40)
        .withValue(PhotoAdjust.saturation, 15)
        .withFrame(angle: 2, crop: const CropBox(.2, .2, .7, .8));
    final store = PhotoStore(data);
    final marker = PhotoMarker((await store.load()).data);
    final photos = scanAndRead(shoot, subfolders: true);
    final ids = [for (final f in photos) marker.ensureRecord(f)];
    marker.change(ids, 'edit', (m) => m.withEdit(edit));
    marker.undo();
    marker.redo();
    await store.save(marker.data);
    final engine = PhotoEngine();
    final jpegs = [for (final f in photos) if (f.jpeg != null) f.jpeg!];
    for (final f in jpegs) {
      try {
        await engine.draw(f, edit, side: 300, width: 300, height: 300);
        await engine.level(f, edit);
      } on PhotoEngineError {
        // The broken ones.
      }
    }
    final result = await savePhotos(engine,
        [for (final f in jpegs) PhotoToSave(f, edit)], to.path, PhotoSize.social);
    await engine.close();
    expect(result.saved.length, greaterThanOrEqualTo(7));
    expect(result.saved.length + result.failed.length, jpegs.length);
    expect(to.listSync(), hasLength(result.saved.length));
    expect(sealOf(shoot), seal);
    final again = (await PhotoStore(data).load()).data;
    expect(again.records.every((r) => r.marks.edit == edit), isTrue);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('ORIGINALS: open, mark, filter, compare, restart, move the folder: '
      'every file stays exactly as it was', () async {
    fill();
    final seal = sealOf(shoot);
    var ids = <String>[];
    for (var run = 0; run < 2; run++) {
      final store = PhotoStore(data);
      final marker = PhotoMarker((await store.load()).data);
      final saver = PhotoSaver(marker, store);
      final reader = PhotoReader();
      final photos = (await reader.scan(shoot, subfolders: true)).photos;
      for (final photo in photos) {
        for (final f in photo.files) {
          await reader.info(f);
          await reader.picture(f); // Large, and both sides of a comparison.
          await reader.picture(f, minSide: 400);
        }
      }
      final found = matchPhotos(photos, marker.records);
      if (run == 1) expect(found.of, hasLength(photos.length));
      ids = [
        for (final f in photos) marker.ensureRecord(f, known: found.of[f.id]),
      ];
      marker.change(ids, 'all', (m) => PhotoMarks(
          stars: run + 1, color: PhotoColor.green, rejected: true,
          keywords: {'run $run'}, editPick: PhotoKind.raw));
      marker.undo();
      marker.redo();
      const filter = PhotoFilter(rejected: RejectFilter.only);
      expect(
          photos.indexed.where(
              (e) => filter.matches(e.$2, marker.record(ids[e.$1])!.marks)),
          hasLength(photos.length));
      await saver.flush();
      expect(saver.lastError, isNull);
      saver.dispose();
      reader.close();
    }
    expect(sealOf(shoot), seal);
    final there = p.join(tmp.path, 'moved');
    Directory(shoot).renameSync(there);
    final now = scanAndRead(there, subfolders: true);
    final marker = PhotoMarker((await PhotoStore(data).load()).data);
    expect(matchPhotos(now, marker.records, moved: true).of,
        hasLength(ids.length));
    expect(sealOf(there), seal);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('FORCED STOP in the middle of a save, ten times: the last good save '
      'opens, and the photos are untouched', () async {
    putPairs(shoot, 40);
    final seal = sealOf(shoot);
    final random = Random(7);
    var next = 1;
    for (var round = 0; round < 10; round++) {
      final child = await Process.start(
          dartProgram(), ['test/photos/saving_child.dart', shoot, data, '$next']);
      var saved = 0, saving = 0;
      final errors = StringBuffer();
      child.stderr.transform(utf8.decoder).listen(errors.write);
      final enough = Completer<void>();
      final done = child.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
        final n = int.parse(line.split(' ').last);
        if (line.startsWith('saved')) {
          saved = n;
        } else {
          saving = n;
        }
        if (n >= next + 2 && !enough.isCompleted) enough.complete();
      }).asFuture<void>();
      await enough.future.timeout(const Duration(seconds: 90),
          onTimeout: () => fail('the child did not start: $errors'));
      await Future<void>.delayed(Duration(milliseconds: random.nextInt(60)));
      child.kill(ProcessSignal.sigkill);
      await child.exitCode;
      await done;

      final loaded = await PhotoStore(data).load();
      expect((loaded.recovered, loaded.damagedFile), (false, null));
      final marks = {for (final r in loaded.data.records) r.marks};
      expect(loaded.data.records, hasLength(40));
      expect(marks, hasLength(1), reason: 'never half of a change');
      final n = int.parse(marks.single.keywords.single.substring(1));
      expect(n, inInclusiveRange(saved, saving));
      expect(marks.single.stars, n % 5 + 1);
      expect(marks.single.edit.value(PhotoAdjust.shadows), n % 90 + 1);
      expect(loaded.data.undo, isNotEmpty);
      next = n + 1;
    }
    expect(Directory(data).listSync().where((f) => f.path.endsWith('.tmp')),
        isEmpty, reason: 'leftovers are tidied up');
    expect(sealOf(shoot), seal);
  }, timeout: const Timeout(Duration(minutes: 5)));

  group('rejects', () {
    late PhotoMarker marker;
    late List<Photo> photos;
    late FolderBin bin;
    setUp(() {
      putPairs(shoot, 4);
      put(shoot, 'only.NEF', nefPhoto('only raw'));
      put(shoot, 'only2.JPG', jpegPhoto('only jpeg'));
      photos = scanPhotos(shoot).photos;
      marker = PhotoMarker(PhotoLibraryData.fresh());
      bin = FolderBin(p.join(tmp.path, 'bin'));
    });

    List<Photo> reject(Set<String> titles) {
      final some = photos.where((f) => titles.contains(f.title)).toList();
      marker.change([for (final f in some) marker.ensureRecord(f)], 'reject',
          (m) => m.withRejected(true));
      return some;
    }

    test('marking moves nothing; the files are exactly those of the '
        'rejected photos', () {
      final seal = sealOf(shoot);
      final some = reject({'DSC_0002', 'only', 'only2'});
      expect(sealOf(shoot), seal);
      List<String> names(RejectFiles c) =>
          [for (final f in filesToRecycle(some, c)) f.name];
      expect(names(RejectFiles.both).toSet(),
          {'DSC_0002.NEF', 'DSC_0002.JPG', 'only.NEF', 'only2.JPG'});
      expect(names(RejectFiles.rawOnly).toSet(), {'DSC_0002.NEF', 'only.NEF'});
      expect(names(RejectFiles.jpegOnly).toSet(), {'DSC_0002.JPG', 'only2.JPG'});
      expect(sealOf(shoot), seal);
    });

    test('Yes moves exactly those; the rest stays as it was', () async {
      final seal = sealOf(shoot);
      final files = filesToRecycle(reject({'DSC_0002'}), RejectFiles.both);
      final results = await recyclePhotos(files, bin);
      expect(results.every((r) => r.moved), isTrue);
      expect(bin.asked.map(p.basename).toSet(), {'DSC_0002.NEF', 'DSC_0002.JPG'});
      expect(sealOf(shoot),
          {...seal}..remove('DSC_0002.NEF')..remove('DSC_0002.JPG'));
      for (final r in results) {
        File(r.now!).renameSync(r.path);
      }
      expect(sealOf(shoot), seal, reason: 'restored');
      expect(matchPhotos(scanPhotos(shoot).photos, marker.records).of,
          hasLength(1), reason: 'the marks are back with them');
    });

    test('a drive without a Recycle Bin: nothing moves, and it says why',
        () async {
      final seal = sealOf(shoot);
      bin.refuse = 'This drive has no Recycle Bin.';
      final results = await recyclePhotos(
          filesToRecycle(reject({'DSC_0001', 'only'}), RejectFiles.both), bin);
      expect(results, hasLength(3));
      expect(results.every((r) => !r.moved && r.why == bin.refuse), isTrue);
      expect(bin.asked, isEmpty);
      expect(sealOf(shoot), seal);
    });

    test('a file that changed or went away meanwhile is not moved', () async {
      final files = filesToRecycle(
          reject({'DSC_0001', 'DSC_0002'}), RejectFiles.jpegOnly);
      File(files[0].path).writeAsBytesSync(jpegPhoto('another photo now'));
      File(files[1].path).deleteSync();
      final results = await recyclePhotos(files, bin);
      expect(results.where((r) => r.moved), isEmpty);
      expect(bin.asked, isEmpty);
      expect(File(files[0].path).existsSync(), isTrue);
    });
  });
}
