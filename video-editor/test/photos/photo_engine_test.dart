// The photo engine (native/photo_engine) and saving new JPEGs. Flutter
// builds the engine before the tests (hook/build.dart).

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:clipforge/core/photos/photo_edit.dart';
import 'package:clipforge/core/photos/photo_library.dart';
import 'package:clipforge/core/photos/photo_scan.dart';
import 'package:clipforge/media/photos/photo_engine.dart';
import 'package:clipforge/media/photos/photo_hdr.dart';
import 'package:clipforge/media/photos/photo_info.dart';
import 'package:clipforge/media/photos/photo_save.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'photo_support.dart';

/// Red, green and blue, 0..255, at a place given as fractions.
List<int> at(DrawnPhoto d, double x, double y) {
  final i = ((d.height - 1) * y).round() * d.width + ((d.width - 1) * x).round();
  return d.pixels.sublist(i * 4, i * 4 + 3);
}

double brightness(DrawnPhoto d) {
  var sum = 0;
  for (var i = 0; i < d.pixels.length; i += 4) {
    sum += d.pixels[i] + d.pixels[i + 1] + d.pixels[i + 2];
  }
  return sum / (d.pixels.length / 4 * 3);
}

/// The mean difference per color, 0..255.
double difference(DrawnPhoto a, DrawnPhoto b) {
  expect((a.width, a.height), (b.width, b.height));
  var sum = 0;
  for (var i = 0; i < a.pixels.length; i++) {
    sum += (a.pixels[i] - b.pixels[i]).abs();
  }
  return sum / (a.pixels.length * .75);
}

/// As Flutter shows [jpeg], [width] pixels wide.
Future<DrawnPhoto> shown(Uint8List jpeg, int width, [int? height]) async {
  final codec = await ui.instantiateImageCodec(jpeg,
      targetWidth: width, targetHeight: height);
  final image = (await codec.getNextFrame()).image;
  final data = await image.toByteData();
  return DrawnPhoto(image.width, image.height, data!.buffer.asUint8List());
}

PhotoFile photoFile(File f) => PhotoFile(
    path: f.path,
    kind: PhotoKind.jpeg,
    size: f.lengthSync(),
    modifiedMs: f.lastModifiedSync().millisecondsSinceEpoch);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  late PhotoEngine engine;
  late PhotoFile big;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('cf engine ');
    engine = PhotoEngine();
    big = photoFile(put(p.join(tmp.path, 'shoot'), 'DSC_0001.JPG',
        jpegPhoto('one', taken: '2025:06:01 10:20:30')));
  });
  tearDown(() async {
    await engine.close();
    tmp.deleteSync(recursive: true);
  });

  Future<DrawnPhoto> draw(PhotoEdit e, {PhotoFile? file, int side = 600}) =>
      engine.draw(file ?? big, e, side: side, width: side, height: side);

  test('this build has the engine', () {
    expect(PhotoEngine.look, greaterThan(0),
        reason: 'Is Rust installed (https://rustup.rs)?');
  });

  test('an unedited photo looks as it does everywhere else', () async {
    final d = await draw(PhotoEdit.none);
    expect((d.width, d.height), (600, 400));
    expect(difference(d, await shown(drawnBig, 600)), lessThan(2.5));
  });

  test('every slider does something, both ways; back at 0 it is gone',
      () async {
    final plain = await draw(PhotoEdit.none);
    for (final a in PhotoAdjust.values) {
      if (a.onlyInAreas) continue;
      final up = await draw(PhotoEdit.none.withValue(a, a.max * .6));
      final down = await draw(PhotoEdit.none.withValue(a, -a.max * .6));
      expect(difference(up, plain), greaterThan(.05), reason: '${a.label} +');
      expect(difference(down, plain), greaterThan(.05), reason: '${a.label} -');
      if (const {
        PhotoAdjust.exposure, PhotoAdjust.shadows, PhotoAdjust.whites,
        PhotoAdjust.highlights, PhotoAdjust.blacks,
      }.contains(a)) {
        expect(brightness(up), greaterThan(brightness(down)), reason: a.label);
      }
    }
    expect(difference(await draw(PhotoEdit.none), plain), 0);
  });

  test('temperature up is warmer, down is colder', () async {
    double warm(DrawnPhoto d) {
      var sum = 0;
      for (var i = 0; i < d.pixels.length; i += 4) {
        sum += d.pixels[i] - d.pixels[i + 2];
      }
      return sum / d.pixels.length;
    }

    final up = await draw(PhotoEdit.none.withValue(PhotoAdjust.temperature, 40));
    final down =
        await draw(PhotoEdit.none.withValue(PhotoAdjust.temperature, -40));
    expect(warm(up), greaterThan(warm(await draw(PhotoEdit.none))));
    expect(warm(down), lessThan(warm(await draw(PhotoEdit.none))));
  });

  group('crop', () {
    // Four colored quarters: which one is where tells what was done.
    late PhotoFile quarters;
    setUp(() async {
      final r = ui.PictureRecorder();
      final c = ui.Canvas(r);
      for (final (x, y, color) in [
        (0.0, 0.0, 0xFFC02020), (300.0, 0.0, 0xFF20C020), //
        (0.0, 200.0, 0xFF2020C0), (300.0, 200.0, 0xFFC0C0C0),
      ]) {
        c.drawRect(ui.Rect.fromLTWH(x, y, 300, 200),
            ui.Paint()..color = ui.Color(color));
      }
      final image = await r.endRecording().toImage(600, 400);
      final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      quarters = photoFile(
          put(p.join(tmp.path, 'q'), 'q.jpg', png.buffer.asUint8List()));
    });
    String color(List<int> c) => c[0] > 150 && c[1] > 150
        ? 'gray'
        : c[0] > 100 ? 'red' : c[1] > 100 ? 'green' : 'blue';
    Future<List<String>> corners(PhotoEdit e) async {
      final d = await draw(e, file: quarters);
      return [
        for (final (x, y) in [(.1, .1), (.9, .1), (.1, .9), (.9, .9)])
          color(at(d, x, y)),
      ];
    }

    test('the box is the part that stays', () async {
      expect(await corners(PhotoEdit.none), ['red', 'green', 'blue', 'gray']);
      final e = PhotoEdit.none
          .withFrame(angle: 0, crop: const CropBox(.55, 0, 1, .45));
      final d = await draw(e, file: quarters);
      expect(d.width / d.height, closeTo(270 / 180, .02));
      expect(await corners(e), everyElement('green'));
    });

    test('a turn to the right turns to the right, with the crop', () async {
      final e = PhotoEdit.none.turnedRight;
      expect(await corners(e), ['blue', 'red', 'gray', 'green']);
      expect(await corners(e.turnedRight), ['gray', 'blue', 'green', 'red']);
      final part = PhotoEdit.none
          .withFrame(angle: 0, crop: const CropBox(0, 0, .45, .45));
      expect(await corners(part.turnedRight), everyElement('red'));
    });

    test('straightening turns to the right, and shows no empty corner',
        () async {
      const photo = PhotoFrame(600, 400);
      const angle = 12.0;
      final e = PhotoEdit.none.withFrame(
          angle: angle, crop: photo.largest(angle: angle));
      final d = await draw(e, file: quarters);
      // The border between left and right leans to the right at the top.
      String where(double y) {
        for (var x = .2; x < .8; x += .01) {
          if (color(at(d, x, y)) != color(at(d, .05, y))) return '$x';
        }
        return '1';
      }

      expect(double.parse(where(.1)), greaterThan(double.parse(where(.9))));
      for (final (x, y) in [(0.0, 0.0), (1.0, 0.0), (0.0, 1.0), (1.0, 1.0)]) {
        expect(at(d, x, y).reduce(math.max), greaterThan(60));
      }
    });

    test('while it is chosen the whole photo is drawn', () async {
      final e = PhotoEdit.none
          .withFrame(angle: 5, crop: const CropBox(.3, .3, .5, .5));
      final d = await engine.draw(quarters, e,
          side: 600, width: 600, height: 600, whole: true);
      expect((d.width, d.height), (600, 400));
      expect(color(at(d, .1, .1)), 'red');
    });

    test('a crop outside the photo in the data does no harm', () async {
      final e = PhotoEdit.fromJson({'angle': 30, 'crop': [-3, -3, 9, 9]});
      final d = await draw(e, file: quarters);
      expect(math.max(d.width, d.height), 600);
    });
  });

  test('a photo taken upright is edited upright', () async {
    final up = photoFile(put(p.join(tmp.path, 'up'), 'up.jpg',
        jpegPhoto('up', orientation: 6)));
    final d = await draw(PhotoEdit.none, file: up);
    expect((d.width, d.height), (400, 600));
    expect(difference(d, await shown(File(up.path).readAsBytesSync(), 400)),
        lessThan(2.5));
  });

  test('a piece of the zoomed picture is that piece', () async {
    final e = PhotoEdit.none.withValue(PhotoAdjust.exposure, 1);
    final all = await engine.draw(big, e, side: 0, width: 2400, height: 2400);
    final piece = await engine.draw(big, e,
        side: 0, width: 2400, height: 2400,
        window: (x: 1000, y: 700, width: 300, height: 200));
    expect((piece.width, piece.height), (300, 200));
    final same = Uint8List(300 * 200 * 4);
    for (var y = 0; y < 200; y++) {
      final from = ((700 + y) * 2400 + 1000) * 4;
      same.setRange(y * 1200, y * 1200 + 1200, all.pixels, from);
    }
    expect(difference(piece, DrawnPhoto(300, 200, same)), lessThan(1.5));
  });

  test('what cannot be edited says so, and the next photo works', () async {
    final dir = p.join(tmp.path, 'broken');
    final bytes = jpegPhoto('x');
    final bad = [
      put(dir, 'empty.jpg', []),
      put(dir, 'text.jpg', 'no photo'.codeUnits),
      put(dir, 'raw.jpg', nefPhoto('raw', noPicture: true)),
      put(dir, 'start.jpg', bytes.sublist(0, 100)),
    ];
    for (final f in bad) {
      await expectLater(draw(PhotoEdit.none, file: photoFile(f)),
          throwsA(isA<PhotoEngineError>()), reason: f.path);
    }
    // Says it is 65000 x 65000: refused before any memory is asked for.
    final huge = Uint8List.fromList(drawnBig);
    for (var i = 2; i < huge.length;) {
      if (huge[i + 1] == 0xC0 || huge[i + 1] == 0xC2) {
        huge.setRange(i + 5, i + 9, [0xFD, 0xE8, 0xFD, 0xE8]);
        break;
      }
      i += 2 + huge[i + 2] * 256 + huge[i + 3];
    }
    for (final side in [0, 600]) {
      await expectLater(
          draw(PhotoEdit.none, side: side,
              file: photoFile(put(dir, 'huge.jpg', huge))),
          throwsA(isA<PhotoEngineError>()));
    }
    final gone = photoFile(bad.first..writeAsStringSync('x'));
    bad.first.deleteSync();
    await expectLater(draw(PhotoEdit.none, file: gone),
        throwsA(isA<PhotoEngineError>()));
    // Damaged in the middle: a picture or an error, never a crash.
    final r = math.Random(5);
    for (var i = 0; i < 25; i++) {
      final copy = Uint8List.fromList(bytes);
      for (var k = 0; k < 20; k++) {
        copy[2 + r.nextInt(copy.length - 2)] = r.nextInt(256);
      }
      try {
        await draw(PhotoEdit.none, side: 256,
            file: photoFile(put(dir, 'noise$i.jpg', copy)));
      } on PhotoEngineError {
        // Said so.
      }
    }
    expect((await draw(PhotoEdit.none)).width, 600);
  });

  test('HDR: darker and brighter photos of one scene become one', () async {
    final files = <PhotoFile>[];
    for (final (i, stops) in [0.0, -2.0, 2.0].indexed) {
      files.add(photoFile(put(p.join(tmp.path, 'shoot'), 'B_$i.JPG',
          await engine.jpeg(big, PhotoEdit.none.withValue(PhotoAdjust.exposure, stops),
              side: 0, quality: 95))));
    }
    final before = sealOf(p.join(tmp.path, 'shoot'));
    final one = PhotoEngine.together(files);
    final d = await draw(PhotoEdit.none, file: one);
    expect((d.width, d.height), (600, 400));
    // As the middle one, not as the others.
    final off = [for (final f in files) difference(d, await draw(PhotoEdit.none, file: f))];
    expect(off[0], lessThan(15), reason: '$off');
    expect(off[0] * 2, lessThan(off[1]), reason: '$off');
    expect(off[0] * 2, lessThan(off[2]), reason: '$off');
    // With the sliders, and saved in every pixel.
    expect(difference(await draw(hdrStart(), file: one), d), greaterThan(1));
    final jpeg = await shown(await engine.jpeg(one, hdrStart(), side: 0, quality: 95), 600);
    expect((jpeg.width, jpeg.height), (600, 400));

    Matcher says(String text) =>
        throwsA(isA<PhotoEngineError>().having((e) => e.message, 'message', contains(text)));
    final small = photoFile(put(p.join(tmp.path, 'shoot'), 'S.JPG',
        await engine.jpeg(big, PhotoEdit.none, side: 300, quality: 95)));
    before.addAll({for (final e in sealOf(p.join(tmp.path, 'shoot')).entries) if (!before.containsKey(e.key)) e.key: e.value});
    await expectLater(draw(PhotoEdit.none, file: PhotoEngine.together([big, small])),
        says('do not have the same size'));
    await expectLater(draw(PhotoEdit.none, file: PhotoEngine.together([big])),
        says('2 to ${PhotoEngine.mostTogether} photos'));
    expect(sealOf(p.join(tmp.path, 'shoot')), before);
  });

  test('after a rest it draws as before', () async {
    final before = await draw2(engine, big);
    await engine.rest();
    expect((await draw2(engine, big)).pixels, before.pixels);
  });

  test('closing while it draws ends quietly', () async {
    final e = PhotoEngine();
    final waiting = e.draw(big, PhotoEdit.none, side: 0, width: 2400, height: 2400);
    final told = expectLater(waiting, throwsA(isA<PhotoEngineError>()));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await e.close();
    await told;
    await expectLater(draw2(e, big), throwsA(isA<PhotoEngineError>()));
  });

  group('saving', () {
    final edit = PhotoEdit.none
        .withValue(PhotoAdjust.shadows, 40)
        .withValue(PhotoAdjust.saturation, 15)
        .withValue(PhotoAdjust.clarity, 30);

    test('two sizes, new names, camera data, and originals as they were',
        () async {
      final shoot = p.dirname(big.path);
      final up = photoFile(put(shoot, 'DSC_0002.JPG',
          jpegPhoto('two', orientation: 6)));
      final seal = sealOf(shoot);
      final to = p.join(tmp.path, 'new');
      Directory(to).createSync();
      final all = [PhotoToSave(big, edit), PhotoToSave(up, PhotoEdit.none)];
      final names = <String>[];
      for (final size in PhotoSize.values) {
        for (var again = 0; again < 2; again++) {
          final r = await savePhotos(engine, all, to, size,
              onProgress: (n, name) => names.add('$n $name'));
          expect(r.failed, isEmpty);
          expect(r.saved, hasLength(2));
        }
      }
      expect(names.take(2), ['0 DSC_0001.JPG', '1 DSC_0002.JPG']);
      expect([for (final f in Directory(to).listSync()) p.basename(f.path)],
          unorderedEquals([
            for (final n in ['1', '2'])
              for (final e in ['social', 'edited', 'video'])
                for (final x in ['', ' (2)']) 'DSC_000$n-$e$x.jpg',
          ]));
      PhotoInfo info(String name) =>
          readPhotoInfo(p.join(to, name), PhotoKind.jpeg);
      final full = info('DSC_0001-edited.jpg');
      expect((full.width, full.height), (2400, 1600));
      expect(full.taken, '2025:06:01 10:20:30');
      final social = info('DSC_0001-social.jpg');
      expect((social.width, social.height), (2048, 1365));
      // Turned for good: no reader turns it a second time.
      final turned = info('DSC_0002-edited.jpg');
      expect((turned.width, turned.height, turned.orientation), (1600, 2400, 1));
      expect(sealOf(shoot), seal);
    });

    test('the saved photo is what the screen showed', () async {
      final screen = await draw(edit);
      for (final size in PhotoSize.values) {
        final saved = await shown(
            await engine.jpeg(big, edit, side: size.side, quality: size.quality),
            600, 400);
        expect(difference(saved, screen), lessThan(4), reason: size.label);
        expect(brightness(saved), closeTo(brightness(screen), 2));
      }
    });

    test('a file that exists is never written over, not even the original',
        () async {
      final dir = p.dirname(big.path);
      final seal = sealOf(dir)['DSC_0001.JPG'];
      put(dir, 'DSC_0001-edited.jpg', 'mine'.codeUnits);
      final r = await savePhotos(
          engine, [PhotoToSave(big, edit)], dir, PhotoSize.full);
      expect(p.basename(r.saved.single), 'DSC_0001-edited (2).jpg');
      expect(File(p.join(dir, 'DSC_0001-edited.jpg')).readAsStringSync(), 'mine');
      expect(sealOf(dir)['DSC_0001.JPG'], seal);
      expect(isAmongOriginals(dir, [big]), isTrue);
      expect(isAmongOriginals(p.join(dir, 'new'), [big]), isTrue);
      expect(isAmongOriginals(p.join(tmp.path, 'other'), [big]), isFalse);
    });

    test('a name in the corner of the copy, and only there', () async {
      final mark = PhotoMark(
          Uint8List(300 * 60)..fillRange(0, 300 * 60, 255), 300, 60);
      final to = Directory(p.join(tmp.path, 'marked'))..createSync();
      final seal = sealOf(p.dirname(big.path));
      Future<DrawnPhoto> saved(PhotoMark? m) async {
        final r = await savePhotos(
            engine, [PhotoToSave(big, PhotoEdit.none)], to.path, PhotoSize.social,
            mark: m);
        expect(r.failed, isEmpty);
        return shown(await File(r.saved.single).readAsBytes(), 600);
      }

      final plain = await saved(null), marked = await saved(mark);
      expect((marked.width, marked.height), (plain.width, plain.height));
      var inside = 0, outside = 0;
      for (var y = 0; y < plain.height; y++) {
        for (var x = 0; x < plain.width; x++) {
          final i = (y * plain.width + x) * 4;
          if ((plain.pixels[i] - marked.pixels[i]).abs() < 24) continue;
          x > plain.width * .6 && y > plain.height * .85 ? inside++ : outside++;
        }
      }
      expect(inside, greaterThan(100));
      expect(outside, 0);
      expect(sealOf(p.dirname(big.path)), seal);
    });

    test('a broken photo or a missing folder is told, the rest is saved',
        () async {
      final to = p.join(tmp.path, 'new');
      final bad = photoFile(put(tmp.path, 'bad.jpg', [1, 2, 3]));
      var r = await savePhotos(engine,
          [PhotoToSave(bad, edit), PhotoToSave(big, edit)], to, PhotoSize.social);
      expect(r.saved, isEmpty);
      expect(r.failed, hasLength(2));
      Directory(to).createSync();
      r = await savePhotos(engine,
          [PhotoToSave(bad, edit), PhotoToSave(big, edit)], to, PhotoSize.social);
      expect(r.saved, hasLength(1));
      expect(r.failed.single.$1, 'bad.jpg');
      var asked = 0;
      r = await savePhotos(engine, List.filled(3, PhotoToSave(big, edit)), to,
          PhotoSize.social, stop: () => ++asked > 2);
      expect(r.stopped, isTrue);
      expect(r.saved, hasLength(1));
      expect(Directory(to).listSync().where((f) => f.path.endsWith('.part')),
          isEmpty);
    });

    test('a file that was swapped or deleted is told and not saved: the '
        'edits are not for it', () async {
      final to = p.join(tmp.path, 'new');
      Directory(to).createSync();
      final file = File(big.path);
      file.writeAsBytesSync(jpegPhoto('somebody else, quite another photo'));
      var r = await savePhotos(engine, [PhotoToSave(big, edit)], to, PhotoSize.social);
      expect(r.failed.single.$2, contains('changed'));
      file.deleteSync();
      r = await savePhotos(engine, [PhotoToSave(big, edit)], to, PhotoSize.social);
      expect(r.failed.single.$2, contains('not in the folder'));
      expect(Directory(to).listSync(), isEmpty);
    });

    test('closing the engine stops in the middle of a photo', () async {
      final to = p.join(tmp.path, 'new');
      Directory(to).createSync();
      var stop = false;
      final saving = savePhotos(engine, [PhotoToSave(big, edit)], to,
          PhotoSize.full, stop: () => stop);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      stop = true;
      final closed = engine.close();
      final r = await saving;
      await closed;
      expect(r.stopped, isTrue);
      expect(r.failed, isEmpty);
      expect(Directory(to).listSync(), isEmpty);
    });
  });
}

Future<DrawnPhoto> draw2(PhotoEngine e, PhotoFile f) =>
    e.draw(f, PhotoEdit.none, side: 100, width: 100, height: 100);
