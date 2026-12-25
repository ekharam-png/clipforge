// Parts of a photo and removed spots: the numbers, the way between the
// screen and the photo, and what the engine draws.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:clipforge/core/photos/photo_area.dart';
import 'package:clipforge/core/photos/photo_edit.dart';
import 'package:clipforge/core/photos/photo_scan.dart';
import 'package:clipforge/media/photos/photo_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'photo_engine_test.dart' show at, photoFile;
import 'photo_support.dart';

const linear = PhotoArea(id: 1, kind: AreaKind.linear, shape: [.5, .3, .5, .6]);
final brush = PhotoArea(id: 2, kind: AreaKind.brush, strokes: [
  BrushMark(const [.2, .2, .4, .2], size: .1, soft: 20),
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the numbers', () {
    final edit = PhotoEdit.none
        .withArea(linear.withValue(PhotoAdjust.exposure, -1))
        .withArea(brush.flipped)
        .withArea(const PhotoArea(
            id: 3, kind: AreaKind.radial, soft: 30, shape: [.5, .5, .2, .1, 100]))
        .withArea(const PhotoArea(id: 9, kind: AreaKind.sky, found: 'abc'))
        .withSpots([
      PhotoSpot(const [.5, .5], size: .02, from: (.1, -.05)),
      PhotoSpot(const [.5, .5, .6, .6], size: .02, fill: true),
      PhotoSpot(const [.5, .5], size: .02, from: (.2, .1), copy: true, blend: true),
    ]);

    test('go to text and back', () {
      final back = PhotoEdit.fromJson(jsonDecode(jsonEncode(edit.toJson())));
      expect(back, edit);
      expect(back.key, edit.key);
      expect(back.nextArea, 10);
      expect(edit.isNone, isFalse);
      final gone = [1, 2, 3, 9].fold(edit, (e, id) => e.withoutArea(id));
      expect(gone.withSpots(const []), PhotoEdit.none);
    });

    test('every difference is one', () {
      for (final other in [
        edit.withArea(linear),
        edit.withArea(brush),
        edit.withArea(brush.flipped.toggled),
        edit.withArea(brush.flipped.withStroke(BrushMark(const [0, 0], size: .1))),
        edit.withSpots([edit.spots.first]),
        edit.withSpots([edit.spots.first.withFill(true), edit.spots.last]),
      ]) {
        expect(other, isNot(edit));
        expect(other.key, isNot(edit.key));
      }
    });

    test('nonsense is left out, never thrown', () {
      final e = PhotoEdit.fromJson({
        'areas': [
          3, null, {}, {'id': 1, 'kind': 'nothing'}, {'id': 1, 'kind': 'sky'},
          {'id': 1, 'kind': 'linear', 'shape': [1, 2, 'x', 4]},
          {'id': 1, 'kind': 'radial', 'shape': [.5, .5, 0, .1, 3]},
          {'id': -4, 'kind': 'brush'},
          {'id': 2, 'kind': 'brush', 'exposure': 1e9, 'strokes': [4, {'points': [1]}]},
          {'id': 2, 'kind': 'brush'},
        ],
        'spots': [1, {}, {'points': [.5, double.nan]}, {'points': [.5, .5], 'size': 99}],
      });
      expect(e.areas, hasLength(1));
      expect(e.areas.single.value(PhotoAdjust.exposure), 5);
      expect(e.areas.single.strokes, isEmpty);
      expect(e.spots.single.size, .5);
      expect(PhotoEdit.fromJson({'areas': 'x', 'spots': {}}), PhotoEdit.none);
    });

    test('light is copied, parts and spots stay with their photo', () {
      final to = edit.withLightOf(PhotoEdit.none.withValue(PhotoAdjust.tint, 5));
      expect(to.areas, edit.areas);
      expect(to.spots, edit.spots);
      expect(PhotoEdit.none.withLightOf(edit), PhotoEdit.none);
    });
  });

  test('from the screen to the photo and back', () {
    const size = PhotoFrame(600, 400);
    expect(PhotoMap(PhotoEdit.none, size).toPhoto(.25, .75), (.25, .75));
    expect(PhotoMap(PhotoEdit.none, size).long, 1);
    // A quarter turn to the right: the top left was the bottom left.
    final (x, y) = PhotoMap(PhotoEdit.none.turnedRight, size).toPhoto(0, 0);
    expect((x, y), (0, 1));
    final r = math.Random(3);
    for (var i = 0; i < 40; i++) {
      var e = PhotoEdit.none;
      for (var n = r.nextInt(4); n > 0; n--) {
        e = e.turnedRight;
      }
      final f = size.turnedBy(e.turns);
      final angle = r.nextDouble() * 40 - 20;
      e = e.withFrame(
          angle: angle,
          crop: f.shrunk(CropBox.centered(r.nextDouble(), r.nextDouble(), .4, .5),
              angle));
      final map = PhotoMap(e, size);
      final a = (r.nextDouble(), r.nextDouble());
      final on = map.toPhoto(a.$1, a.$2);
      final back = map.toShown(on.$1, on.$2);
      expect(back.$1, closeTo(a.$1, 1e-6));
      expect(back.$2, closeTo(a.$2, 1e-6));
      expect(on.$1, inInclusiveRange(-.01, 1.01));
      expect(on.$2, inInclusiveRange(-.01, 1.01));
    }
  });

  group('the engine', () {
    late Directory tmp;
    late PhotoEngine engine;
    late PhotoFile file;

    /// Blue above, green below, a red disc in the middle of the lower half,
    /// and a small black dot in the sky.
    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('cf areas ');
      engine = PhotoEngine();
      final r = ui.PictureRecorder();
      final c = ui.Canvas(r);
      void box(double t, double b, int color) => c.drawRect(
          ui.Rect.fromLTRB(0, t, 600, b), ui.Paint()..color = ui.Color(color));
      box(0, 200, 0xFF6FA0E0);
      box(200, 400, 0xFF306020);
      c.drawCircle(const ui.Offset(300, 300), 60,
          ui.Paint()..color = const ui.Color(0xFFC03020));
      c.drawCircle(const ui.Offset(120, 80), 6,
          ui.Paint()..color = const ui.Color(0xFF101010));
      final image = await r.endRecording().toImage(600, 400);
      final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      file = photoFile(
          put(p.join(tmp.path, 'a'), 'a.jpg', png.buffer.asUint8List()));
    });
    tearDown(() async {
      await engine.close();
      tmp.deleteSync(recursive: true);
    });

    Future<DrawnPhoto> draw(PhotoEdit e, {int show = 0}) => engine.draw(
        file, e, side: 600, width: 600, height: 600, show: show);
    int light(DrawnPhoto d, double x, double y) =>
        at(d, x, y).fold(0, (a, b) => a + b);

    PhotoEdit darker(PhotoArea a) =>
        PhotoEdit.none.withArea(a.withValue(PhotoAdjust.exposure, -2));

    test('a gradient, a circle and the brush change their part only', () async {
      final plain = await draw(PhotoEdit.none);
      Future<void> check(PhotoArea a, (double, double) inside,
          (double, double) outside) async {
        final d = await draw(darker(a));
        expect(light(d, inside.$1, inside.$2),
            lessThan(light(plain, inside.$1, inside.$2) * .8), reason: a.label);
        expect(at(d, outside.$1, outside.$2), at(plain, outside.$1, outside.$2),
            reason: a.label);
        final i = await draw(darker(a.flipped));
        expect(at(i, inside.$1, inside.$2), at(plain, inside.$1, inside.$2),
            reason: '${a.label} inverted');
        expect(light(i, outside.$1, outside.$2),
            lessThan(light(plain, outside.$1, outside.$2) * .8));
        expect(at(await draw(darker(a.toggled)), inside.$1, inside.$2),
            at(plain, inside.$1, inside.$2), reason: '${a.label} off');
      }

      await check(linear, (.5, .1), (.5, .9));
      await check(
          const PhotoArea(id: 1, kind: AreaKind.radial, soft: 10,
              shape: [.5, .75, .1, .1, 0]),
          (.5, .75), (.1, .2));
      await check(brush, (.3, .2), (.8, .8));
      // Painted away again.
      final d = await draw(darker(brush.withStroke(BrushMark(
          const [.3, .2], size: .08, soft: 0, erase: true))));
      expect(at(d, .3, .2), at(plain, .3, .2));
      expect(light(d, .2, .2), lessThan(light(plain, .2, .2) * .8));
    });

    test('a part stays on its thing when the photo is turned', () async {
      final e = darker(brush);
      final turned = await draw(e.turnedRight);
      final plain = await draw(PhotoEdit.none.turnedRight);
      final (x, y) =
          PhotoMap(e.turnedRight, const PhotoFrame(600, 400)).toShown(.3, .2);
      expect(light(turned, x, y), lessThan(light(plain, x, y) * .8));
      expect(at(turned, .1, .9), at(plain, .1, .9));
    });

    test('finds the sky, and the thing in a box', () async {
      final plain = await draw(PhotoEdit.none);
      final sky = await engine.select(file);
      expect(sky, isNotNull);
      var d = await draw(
          darker(PhotoArea(id: 1, kind: AreaKind.sky, found: sky)));
      expect(light(d, .8, .3), lessThan(light(plain, .8, .3) * .8));
      expect(at(d, .1, .8), at(plain, .1, .8));

      final disc =
          await engine.select(file, around: const CropBox(.35, .55, .65, .95));
      final area = PhotoArea(id: 1, kind: AreaKind.subject, found: disc);
      d = await draw(darker(area));
      expect(light(d, .5, .75), lessThan(light(plain, .5, .75) * .8));
      expect(at(d, .37, .58), at(plain, .37, .58));
      // Shown in red.
      d = await draw(PhotoEdit.none.withArea(area), show: 1);
      expect(at(d, .5, .75)[0], greaterThan(at(plain, .5, .75)[0]));
      expect(at(d, .1, .1), at(plain, .1, .1));
      // Nothing there.
      expect(await engine.select(file, around: const CropBox(0, 0, 1, 1)),
          isNull);
    });

    test('nonsense for a found part does no harm', () async {
      await draw(darker(const PhotoArea(id: 1, kind: AreaKind.sky, found: '§x')));
    });

    test('grass and snow are found by themselves', () async {
      final plain = await draw(PhotoEdit.none);
      final grass = await engine.select(file, what: AreaKind.grass);
      expect(grass, isNotNull);
      final d = await draw(
          darker(PhotoArea(id: 1, kind: AreaKind.grass, found: grass)));
      expect(light(d, .1, .8), lessThan(light(plain, .1, .8) * .8));
      expect(at(d, .8, .3), at(plain, .8, .3));
      expect(await engine.select(file, what: AreaKind.snow), isNull);
    });

    test('a thing is seen twice, also turned, moved and after the first one '
        'is removed', () async {
      final plain = await draw(PhotoEdit.none);
      final red = at(plain, .5, .75);
      final copy = PhotoSpot(const [.5, .75], size: .12, soft: 20, copy: true)
          .beside(const PhotoFrame(600, 400));
      expect(copy.points, [closeTo(.74, .001), closeTo(.75, .001)]);
      expect(copy.from!.$1, closeTo(-.24, .001));
      final far = copy.movedBy(-.54, 0);
      for (final turn in [false, true]) {
        var e = PhotoEdit.none.withSpots([
          far, PhotoSpot(const [.5, .75], size: .12, fill: true),
        ]);
        if (turn) e = e.turnedRight;
        final d = await draw(e);
        List<int> there(double x, double y) {
          final (a, b) = PhotoMap(e, const PhotoFrame(600, 400)).toShown(x, y);
          return at(d, a, b);
        }

        for (final (i, v) in there(.2, .75).indexed) {
          expect(v, closeTo(red[i], 6), reason: 'the copy, $turn');
        }
        expect(there(.5, .75)[0], lessThan(red[0] - 60), reason: 'removed');
      }
      expect(at(await draw(PhotoEdit.none.withSpots([far.withBlend(true)])),
          .5, .75), red);
    });

    test('a spot is covered, from a place that can be changed', () async {
      final plain = await draw(PhotoEdit.none);
      expect(light(plain, .2, .2), lessThan(150));
      for (final fill in [false, true]) {
        for (final turn in [false, true]) {
          var e = PhotoEdit.none.withSpots(
              [PhotoSpot(const [.2, .2], size: .04, fill: fill)]);
          if (turn) e = e.turnedRight;
          final way = await engine.cover(file, e, 0);
          expect(way, isNotNull);
          e = e.withSpots([e.spots.first.withFrom(way)]);
          final other = await engine.cover(file, e, 0);
          expect(other, isNot(way));
          final d = await draw(e);
          final (x, y) =
              PhotoMap(e, const PhotoFrame(600, 400)).toShown(.2, .2);
          expect(at(d, x, y)[2], greaterThan(190), reason: '$fill $turn');
        }
      }
      expect(await engine.cover(file, PhotoEdit.none, 3), isNull);
    });
  });
}
