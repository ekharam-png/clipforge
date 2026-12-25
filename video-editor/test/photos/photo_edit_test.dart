// The numbers of an edit, the crop rules, and edits in the photo data.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:clipforge/core/photos/photo_edit.dart';
import 'package:clipforge/core/photos/photo_library.dart';
import 'package:clipforge/core/photos/photo_marker.dart';
import 'package:clipforge/core/photos/photo_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'photo_support.dart';

void main() {
  final edited = PhotoEdit.none
      .withValue(PhotoAdjust.shadows, 29)
      .withValue(PhotoAdjust.exposure, .8)
      .withLook(30)
      .withFrame(angle: 2.5, crop: const CropBox(.1, .2, .8, .9))
      .turnedRight;

  group('an edit', () {
    test('nothing edited is nothing, also after going back to 0', () {
      final back = PhotoEdit.none
          .withValue(PhotoAdjust.clarity, 30)
          .withLook(30)
          .withValue(PhotoAdjust.clarity, 0);
      expect(back, PhotoEdit.none);
      expect(back.look, 0);
      expect(back.toJson(), isEmpty);
      expect(back.key, '');
      expect(PhotoEdit.none.withLook(30), PhotoEdit.none);
      expect(PhotoEdit.none.withFrame(angle: 0, crop: CropBox.all),
          PhotoEdit.none);
      expect(PhotoEdit.none.turnedRight.turnedLeft, PhotoEdit.none);
    });

    test('goes to text and back', () {
      final text = jsonEncode(edited.toJson());
      expect(PhotoEdit.fromJson(jsonDecode(text)), edited);
      expect(PhotoEdit.fromJson(jsonDecode(text)).key, edited.key);
      expect(edited.withValue(PhotoAdjust.tint, 1).key, isNot(edited.key));
    });

    test('values stay in their range, and nonsense is left out', () {
      expect(PhotoEdit.none.withValue(PhotoAdjust.exposure, 99)
          .value(PhotoAdjust.exposure), 5);
      expect(PhotoEdit.none.withValue(PhotoAdjust.shadows, double.nan),
          PhotoEdit.none);
      expect(PhotoEdit.fromJson({
        'shadows': 'much', 'clarity': 1e9, 'crop': [1, 2], 'angle': null, //
        'turns': 7,
      }).toJson(), {'clarity': 100.0, 'turns': 3});
      for (final j in [null, 3, 'x', [], {'crop': [.9, 0, .1, 1]}]) {
        expect(PhotoEdit.fromJson(j), PhotoEdit.none);
      }
    });

    test('an old edit keeps the look it was made with', () {
      expect(edited.withLook(31).look, 30);
      final pasted = PhotoEdit.none.withLightOf(edited);
      expect(pasted.look, 30);
      expect(pasted.hasFrame, isFalse);
      expect(pasted.value(PhotoAdjust.shadows), 29);
    });
  });

  group('crop and straighten', () {
    const photo = PhotoFrame(6000, 4000);

    test('the largest box fits exactly, for every shape and angle', () {
      for (final angle in [-45.0, -10.0, -.3, 0.0, 3.5, 30.0, 45.0]) {
        for (final shape in [null, 1.0, 16 / 9, 9 / 16, 4 / 5]) {
          final c = photo.largest(shape: shape, angle: angle);
          expect(photo.shapeOf(c), closeTo(shape ?? 1.5, 1e-9));
          expect(photo.fits(c, angle), isTrue, reason: '$angle $shape');
          final more = CropBox.centered(.5, .5, c.width * 1.01, c.height * 1.01);
          expect(photo.fits(more, angle), isFalse, reason: '$angle $shape');
        }
      }
      expect(photo.largest().isNear(CropBox.all), isTrue);
    });

    test('straightening makes the crop smaller and back, never empty', () {
      var c = CropBox.all;
      var was = 0.0;
      for (final a in [5.0, 20.0, -13.0, 0.0]) {
        c = photo.straightened(c, was, a);
        expect(photo.fits(c, a), isTrue);
        was = a;
      }
      expect(c.isNear(CropBox.all), isTrue);
      // A crop made by hand that fits stays where it is.
      const mine = CropBox(.3, .3, .6, .7);
      expect(photo.straightened(mine, 0, 3), mine);
      // One in the corner gets smaller, keeps its shape and its middle.
      const corner = CropBox(0, 0, .4, .4);
      final now = photo.straightened(corner, 0, 10);
      expect(photo.fits(now, 10), isTrue);
      expect(photo.shapeOf(now), closeTo(photo.shapeOf(corner), 1e-6));
      expect(now.centerX, closeTo(.2, 1e-9));
      expect(now.width, inExclusiveRange(.05, .4));
    });

    test('any box ends up on the photo', () {
      final r = Random(3);
      for (var i = 0; i < 2000; i++) {
        final angle = r.nextDouble() * 90 - 45;
        final c = CropBox.centered(r.nextDouble() * 2 - .5,
            r.nextDouble() * 2 - .5, r.nextDouble() * 2 + .01,
            r.nextDouble() * 2 + .01);
        final f = photo.shrunk(c, angle);
        expect(photo.fits(f, angle), isTrue);
        expect(f.width, greaterThan(0));
        expect(PhotoEdit.none.withFrame(angle: angle, crop: c).fitted(photo)
            .crop, isNotNull);
      }
    });

    test('a quarter turn takes the crop with it; four are none', () {
      final e = PhotoEdit.none
          .withFrame(angle: 0, crop: const CropBox(.1, .2, .5, .9));
      final (w, h) = e.sizeOf(photo);
      final (tw, th) = e.turnedRight.sizeOf(photo);
      expect(tw, closeTo(h, 1e-3));
      expect(th, closeTo(w, 1e-3));
      expect(e.turnedRight.crop!.isNear(const CropBox(.1, .1, .8, .5)), isTrue);
      expect(
          e.turnedRight.turnedRight.turnedRight.turnedRight.crop!
              .isNear(e.crop!),
          isTrue);
      expect(e.turnedRight.turnedLeft.crop!.isNear(e.crop!), isTrue);
    });

    test('a pasted crop keeps its shape on a photo of another shape', () {
      final square = PhotoEdit.none.withFrame(
          angle: 0, crop: photo.largest(shape: 1));
      const tall = PhotoFrame(4000, 6000);
      final same = PhotoEdit.none.withFrameOf(square, was: photo, to: photo);
      expect(same.crop, square.crop);
      final other = PhotoEdit.none.withFrameOf(square, was: photo, to: tall);
      final (w, h) = other.sizeOf(tall);
      expect(w / h, closeTo(1, 1e-6));
    });
  });

  group('edits in the photo data', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('cf edit '));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('undo, redo and a restart keep them', () async {
      final shoot = p.join(tmp.path, 'shoot'), data = p.join(tmp.path, 'data');
      putPairs(shoot, 3);
      final seal = sealOf(shoot);
      var marker = PhotoMarker(PhotoLibraryData.fresh());
      final saver = PhotoSaver(marker, PhotoStore(data));
      final ids = [for (final f in scanAndRead(shoot)) marker.ensureRecord(f)];
      marker.change(ids, 'Shadows +29', (m) => m.withEdit(edited));
      marker.change([ids[0]], '4 stars', (m) => m.withStars(4));
      marker.change([ids[0]], 'No edits', (m) => m.withEdit(PhotoEdit.none));
      await saver.flush();
      saver.dispose();

      marker = PhotoMarker((await PhotoStore(data).load()).data);
      expect(marker.record(ids[0])!.marks, stars(4));
      expect(marker.record(ids[1])!.marks.edit, edited);
      marker.undo();
      expect(marker.record(ids[0])!.marks.edit, edited);
      expect(marker.record(ids[0])!.marks.stars, 4);
      marker.undo();
      marker.undo();
      expect(marker.record(ids[2])!.marks.isEmpty, isTrue);
      marker.redo();
      expect(marker.record(ids[2])!.marks.edit, edited);
      expect(sealOf(shoot), seal);
    });

    test('other marks and edits leave each other alone', () {
      final m = PhotoMarks.none.withEdit(edited);
      expect(m.isEmpty, isFalse);
      for (final other in [
        m.withStars(3), m.withColor(PhotoColor.red), m.withRejected(true),
        m.withLabels({'a'}), m.withAlbums({'a'}), m.withKeywords({'a'}),
        m.withEditPick(PhotoKind.raw),
      ]) {
        expect(other.edit, edited);
        expect(other, isNot(m));
        expect(PhotoMarks.fromJson(other.toJson()), other);
      }
    });

    test('a file of phase 1 opens as it was', () {
      final old = PhotoLibraryData.fromJson({
        'photoSchemaVersion': 1,
        'photos': [
          {'id': 'a', 'dir': '/x', 'key': 'k', 'stars': 5},
        ],
      });
      expect(old.records.single.marks, stars(5));
    });
  });
}
