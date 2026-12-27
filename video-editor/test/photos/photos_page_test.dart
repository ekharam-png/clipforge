// The Photos page: keys, marks, filters, comparing, rejects, a folder that
// moved. The whole app with real pictures is integration_test/photos_app_test.

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'dart:ui' show AppExitResponse;

import 'package:clipforge/core/model/project.dart';
import 'package:clipforge/core/photos/photo_area.dart';
import 'package:clipforge/core/photos/photo_edit.dart';
import 'package:clipforge/core/photos/photo_library.dart';
import 'package:clipforge/core/storage/file_project_store.dart';
import 'package:clipforge/media/photos/photo_engine.dart';
import 'package:clipforge/ui/app_menu.dart';
import 'package:clipforge/ui/home/home_screen.dart';
import 'package:clipforge/ui/photos/photo_bars.dart';
import 'package:clipforge/ui/photos/photo_cropper.dart';
import 'package:clipforge/ui/photos/photo_menu.dart';
import 'package:clipforge/ui/photos/photo_pane.dart';
import 'package:clipforge/ui/photos/photo_pictures.dart';
import 'package:clipforge/ui/photos/photo_session.dart';
import 'package:clipforge/ui/photos/photo_to_video.dart';
import 'package:clipforge/ui/photos/photos_screen.dart';
import 'package:clipforge/ui/publish_service.dart';
import 'package:clipforge/ui/services.dart';
import 'package:clipforge/ui/theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../ui/fakes.dart';
import 'photo_engine_test.dart' show photoFile;
import 'photo_support.dart';

class _Folders extends FakePublishService {
  _Folders() : super(FakeFileService());
  String? next;
  @override
  Future<String?> chooseFolder({String title = kChooseKitFolder}) async => next;
}

void _no() {}
final _nothing = PhotoMenuDoes(
    openFolder: _no, save: _no, video: _no, hdr: _no, moveRejects: _no, //
    leave: _no, copy: _no, crop: _no, parts: _no, spots: _no, before: _no,
    zoom: _no, keywords: _no, paste: ({crop = false}) {}, recipe: (_) {});

void main() {
  setUpAll(() => loadFonts(windows: true));
  late Directory tmp;
  late String shoot;
  late FolderBin bin;
  late _Folders folders;

  setUp(() {
    tmp = Directory(Directory.systemTemp
        .createTempSync('cf photos page ')
        .resolveSymbolicLinksSync());
    shoot = p.join(tmp.path, 'Shoot 1');
    bin = FolderBin(p.join(tmp.path, 'bin'));
    folders = _Folders()..next = shoot;
  });
  tearDown(() async {
    for (var i = 0; i < 20; i++) {
      try {
        return tmp.deleteSync(recursive: true);
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  });

  /// Lets files be read and the screen follow, until [ok].
  Future<void> until(WidgetTester t, bool Function() ok, String what) async {
    for (var i = 0; i < 800; i++) {
      if (ok()) return;
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await t.pump(const Duration(milliseconds: 20));
    }
    fail('waited too long for: $what');
  }

  /// Runs [work] to its end. (Awaiting it would stand still: half of it
  /// waits for files, half for the test's own clock.)
  Future<void> go(WidgetTester t, Future<Object?> Function() work) async {
    var done = false;
    work().whenComplete(() => done = true);
    await until(t, () => done, 'the work');
  }

  PhotoSession session(WidgetTester t) =>
      t.state<PhotosScreenState>(find.byType(PhotosScreen)).session!;

  Future<PhotoSession> open(WidgetTester t,
      {bool folder = true, Fakes? fakes, Size size = const Size(1280, 800)}) async {
    t.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    Widget page(Widget home) => ProviderScope(
      key: UniqueKey(),
      overrides: [
        photosSupportedProvider.overrideWithValue(true),
        photoDataDirProvider.overrideWithValue(() async => p.join(tmp.path, 'marks')),
        photoCacheDirProvider.overrideWithValue(() async => p.join(tmp.path, 'small')),
        photoFacesDirProvider.overrideWithValue(() async => p.join(tmp.path, 'faces')),
        recycleBinProvider.overrideWithValue(bin),
        publishServiceProvider.overrideWithValue(folders),
      ],
      child: home,
    );
    await t.pumpWidget(fakes == null
        ? page(MaterialApp(theme: buildAppTheme(), home: const PhotosScreen()))
        // With the menu bar of the window.
        : fakes.app(page(const PhotosScreen()), menuBar: true));
    await until(t, () =>
        t.state<PhotosScreenState>(find.byType(PhotosScreen)).session != null,
        'the page');
    final s = session(t);
    if (folder) {
      await go(t, () => s.openFolder(shoot));
      await until(t, () => s.photos.isNotEmpty, 'the photos');
      await go(t, () => s.allDone);
      await t.pump();
    }
    return s;
  }

  /// Saves and closes the page, as going back does.
  Future<void> close(WidgetTester t) async {
    await go(t, () => session(t).finish());
    await t.pumpWidget(const SizedBox());
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await t.pump(const Duration(seconds: 5));
  }

  /// Marking asks the disk first, and may read files.
  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 6; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await t.pump();
    }
    await t.pump(const Duration(milliseconds: 400));
  }

  Finder key(String k) => find.byKey(ValueKey(k));
  Future<void> tap(WidgetTester t, String k) async {
    await t.tap(key(k).first);
    await settle(t);
  }

  /// The same after scrolling to it.
  Future<void> see(WidgetTester t, String k) async {
    await t.ensureVisible(key(k));
    await t.pump();
    await tap(t, k);
  }

  Future<void> press(WidgetTester t, LogicalKeyboardKey k,
      {PhysicalKeyboardKey? at}) async {
    await t.sendKeyEvent(k, physicalKey: at);
    await settle(t);
  }

  List<int> starsOf(PhotoSession s) =>
      [for (final f in s.photos) s.marksOf(f).stars];

  testWidgets('keys: arrows, stars, reject and clear, undo and redo',
      (t) async {
    putPairs(shoot, 3);
    final s = await open(t);
    await press(t, LogicalKeyboardKey.digit4);
    await press(t, LogicalKeyboardKey.arrowRight);
    await press(t, LogicalKeyboardKey.numpad2);
    expect(starsOf(s), [4, 2, 0]);
    await press(t, LogicalKeyboardKey.digit0);
    expect(starsOf(s), [4, 0, 0]);
    await press(t, LogicalKeyboardKey.keyX);
    expect(s.marksOf(s.photos[1]).rejected, isTrue);
    await press(t, LogicalKeyboardKey.keyX);
    expect(s.marksOf(s.photos[1]).rejected, isTrue, reason: 'X only rejects');
    await press(t, LogicalKeyboardKey.keyU);
    expect(s.marksOf(s.photos[1]).rejected, isFalse);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await press(t, LogicalKeyboardKey.keyZ);
    expect(s.marksOf(s.photos[1]).rejected, isTrue);
    await press(t, LogicalKeyboardKey.keyY);
    expect(s.marksOf(s.photos[1]).rejected, isFalse);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await close(t);
  });

  PhotoEdit editOf(PhotoSession s, int i) => s.marksOf(s.photos[i]).edit;

  /// Draws a slider aside in several steps.
  Future<void> pull(WidgetTester t, String of, double by) async {
    final slider = find.descendant(of: key(of), matching: find.byType(Slider));
    await t.ensureVisible(slider);
    await t.pump();
    final hand = await t.startGesture(t.getCenter(slider),
        kind: PointerDeviceKind.mouse);
    for (var i = 1; i <= 5; i++) {
      await hand.moveBy(Offset(by / 5, 0));
      await t.pump();
    }
    await hand.up();
    await settle(t);
  }

  Future<void> ctrl(WidgetTester t, LogicalKeyboardKey k,
      {bool shift = false}) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    if (shift) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await press(t, k);
    if (shift) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(t);
  }

  /// Draws with the mouse over the photo, from one place to others
  /// (fractions of the picture on the screen).
  Future<void> drag(WidgetTester t, List<(double, double)> way) async {
    final box = t.getRect(key('photo-local'));
    Offset at((double, double) p) =>
        box.topLeft + Offset(box.width * p.$1, box.height * p.$2);
    final hand =
        await t.startGesture(at(way.first), kind: PointerDeviceKind.mouse);
    await t.pump();
    for (var i = 1; i < way.length; i++) {
      for (var k = 1; k <= 4; k++) {
        await hand.moveTo(Offset.lerp(at(way[i - 1]), at(way[i]), k / 4)!);
        await t.pump();
      }
    }
    await hand.up();
    await settle(t);
    await hand.removePointer();
  }

  /// A scene: sky above, field below, a red disc in it.
  Future<List<int>> scene(WidgetTester t) async => (await t.runAsync(() async {
        final r = ui.PictureRecorder();
        final c = ui.Canvas(r);
        void box(double top, double bottom, int color) => c.drawRect(
            ui.Rect.fromLTRB(0, top, 1200, bottom),
            ui.Paint()..color = ui.Color(color));
        box(0, 400, 0xFF6FA0E0);
        box(400, 800, 0xFF306020);
        c.drawCircle(const ui.Offset(600, 600), 120,
            ui.Paint()..color = const ui.Color(0xFFC03020));
        final image = await r.endRecording().toImage(1200, 800);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        final png = photoFile(
            put(p.join(tmp.path, 'png'), 'scene.png', data!.buffer.asUint8List()));
        final engine = PhotoEngine();
        final jpeg =
            await engine.jpeg(png, PhotoEdit.none, side: 0, quality: 95);
        await engine.close();
        return jpeg;
      }))!;

  testWidgets('parts: sky, subject, brush, gradient and circle, each with '
      'its own sliders', (t) async {
    put(shoot, 'A.JPG', await scene(t));
    put(shoot, 'B.JPG', await scene(t));
    final seal = sealOf(shoot);
    final s = await open(t);
    await press(t, LogicalKeyboardKey.keyE);
    await until(t, () => key('photo-edited').evaluate().isNotEmpty, 'a picture');
    await press(t, LogicalKeyboardKey.keyM);
    await until(t, () => key('photo-local').evaluate().isNotEmpty, 'the tool');
    List<PhotoArea> areas() => editOf(s, 0).areas;

    await tap(t, 'area-new-sky');
    await until(t, () => areas().length == 1, 'the sky');
    await settle(t);
    expect(areas().single.kind, AreaKind.sky);
    expect(find.text('Sky'), findsOneWidget, reason: 'the choice is folded');
    await see(t, 'section-photo.Light');
    await pull(t, 'area-adjust-exposure', -40);
    expect(areas().single.value(PhotoAdjust.exposure), lessThan(-.5));
    expect(editOf(s, 0).value(PhotoAdjust.exposure), 0);
    expect(s.marker.undoName, startsWith('Sky: Exposure -'));

    // A box around the disc.
    await see(t, 'section-photo.part.add');
    await see(t, 'area-new-subject');
    await drag(t, [(.35, .55), (.65, .95)]);
    await until(t, () => areas().length == 2, 'the subject');
    expect(areas().last.found, isNotEmpty);

    // The brush: one stroke is one step; erasing is another.
    await see(t, 'section-photo.part.add');
    await see(t, 'area-new-brush');
    await until(t, () => areas().length == 3, 'the brush');
    await settle(t);
    await drag(t, [(.2, .2), (.4, .2), (.4, .3)]);
    final stroke = areas().last.strokes.single;
    expect(stroke.points.length, greaterThan(6));
    expect(stroke.points.take(2), [closeTo(.2, .01), closeTo(.2, .01)]);
    await press(t, LogicalKeyboardKey.bracketRight);
    await tap(t, 'brush-erase');
    await drag(t, [(.3, .2)]);
    expect(areas().last.strokes.last.erase, isTrue);
    expect(areas().last.strokes.last.size, greaterThan(stroke.size));
    await ctrl(t, LogicalKeyboardKey.keyZ);
    expect(areas().last.strokes, [stroke]);

    // A gradient and a circle, drawn and then moved by a handle.
    await see(t, 'section-photo.part.add');
    await see(t, 'area-new-linear');
    await drag(t, [(.5, .2), (.5, .6)]);
    expect(areas().last.shape,
        [for (final v in [.5, .2, .5, .6]) closeTo(v, .01)]);
    await drag(t, [(.5, .6), (.6, .8)]);
    expect(areas().last.shape,
        [for (final v in [.5, .2, .6, .8]) closeTo(v, .01)]);
    await see(t, 'section-photo.part.add');
    await see(t, 'area-new-radial');
    await drag(t, [(.5, .5), (.6, .7)]);
    // (radii in long sides: the photo is 3:2)
    expect(areas().last.shape,
        [for (final v in [.5, .5, .1, .2 / 1.5]) closeTo(v, .01), anything]);
    await drag(t, [(.5, .5), (.3, .4)]);
    expect(areas().last.shape.take(2), [closeTo(.3, .01), closeTo(.4, .01)]);
    expect(areas(), hasLength(5));

    // All but this, off, and away again.
    await t.ensureVisible(key('area-invert'));
    await tap(t, 'area-invert');
    expect(areas().last.inverted, isTrue);
    await see(t, 'area-eye-5');
    expect(areas().last.off, isTrue);
    await press(t, LogicalKeyboardKey.delete);
    expect(areas(), hasLength(4));
    await ctrl(t, LogicalKeyboardKey.keyZ);
    expect(areas(), hasLength(5));

    // The next photo has none; the tool stays open.
    await press(t, LogicalKeyboardKey.arrowRight);
    expect(key('area-1'), findsNothing);
    expect(key('area-new-sky'), findsOneWidget);
    await press(t, LogicalKeyboardKey.escape);
    expect(key('edit-sliders'), findsOneWidget);
    expect(s.view, PhotoView.edit);
    expect(sealOf(shoot), seal);
    await close(t);
  });

  testWidgets('parts on a turned and cropped photo lie where they were drawn',
      (t) async {
    put(shoot, 'A.JPG', await scene(t));
    final s = await open(t);
    await go(t, () => s.edit([s.photos.first], 'Turn', (e) => e.turnedRight
        .withFrame(angle: 0, crop: const CropBox(0, 0, .5, .5))));
    await press(t, LogicalKeyboardKey.keyE);
    await until(t, () => key('photo-edited').evaluate().isNotEmpty, 'a picture');
    await press(t, LogicalKeyboardKey.keyM);
    await until(t, () => key('photo-local').evaluate().isNotEmpty, 'the tool');
    await tap(t, 'area-new-linear');
    // (a hair inside: the corner itself can fall between two pixels)
    await drag(t, [(.002, .002), (.998, .998)]);
    // Top left of the turned photo: bottom left of the photo.
    expect(editOf(s, 0).areas.single.shape,
        [for (final v in [0, 1, .5, .5]) closeTo(v, .01)]);
    await close(t);
  });

  testWidgets('spots: a click covers one, a stroke rebuilds, both can be '
      'brought back', (t) async {
    put(shoot, 'A.JPG', await scene(t));
    final s = await open(t);
    await press(t, LogicalKeyboardKey.keyE);
    await until(t, () => key('photo-edited').evaluate().isNotEmpty, 'a picture');
    await press(t, LogicalKeyboardKey.keyH);
    await until(t, () => key('photo-local').evaluate().isNotEmpty, 'the tool');
    List<PhotoSpot> spots() => editOf(s, 0).spots;
    await drag(t, [(.2, .2)]);
    await drag(t, [(.8, .3)]);
    await until(t, () => spots().length == 2, 'two spots');
    await settle(t);
    expect(spots().first.points, [closeTo(.2, .01), closeTo(.2, .01)]);
    expect(spots().last.from, isNotNull);
    final from = spots().last.from;
    await tap(t, 'spot-other');
    await until(t, () => spots().last.from != from, 'another place');
    await drag(t, [(.4, .7), (.6, .7)]);
    await until(t, () => spots().length == 3, 'the stroke');
    await settle(t);
    expect(spots().last.fill, isTrue);
    expect(find.text('3 spots removed.'), findsOneWidget);
    // A thing twice: painted, dragged away, once more, blended in.
    await see(t, 'spots-copy');
    await drag(t, [(.4, .5), (.44, .5)]);
    await until(t, () => spots().length == 4, 'the copy');
    await settle(t);
    PhotoSpot copy() => spots()[3];
    expect(copy().copy, isTrue);
    double shown(PhotoSpot c) => c.points.first + c.from!.$1;
    expect(shown(copy()), closeTo(.4, .01));
    final x = copy().points.first + .02, y = copy().points[1];
    await drag(t, [(x, y), (x + .05, y + .1), (x + .1, y + .2)]);
    await settle(t);
    expect(spots(), hasLength(4));
    expect(copy().points[1], closeTo(.7, .01));
    expect(shown(copy()), closeTo(.4, .01));
    await see(t, 'copy-blend');
    expect(copy().blend, isTrue);
    await see(t, 'copy-again');
    await until(t, () => spots().length == 5, 'one more');
    await settle(t);
    expect(find.text('2 copies.'), findsOneWidget);
    await see(t, 'copy-remove');
    expect(spots(), hasLength(4));
    await see(t, 'spots-remove');
    expect(find.text('3 spots removed.'), findsOneWidget);
    // Click the first one: it is chosen, not covered again.
    await drag(t, [(.2, .2)]);
    expect(spots(), hasLength(4));
    await tap(t, 'spot-remove');
    expect(spots(), hasLength(3));
    expect(spots().first.points.first, closeTo(.8, .01));
    await ctrl(t, LogicalKeyboardKey.keyZ);
    expect(spots(), hasLength(4));
    await close(t);
  });

  testWidgets('a ready-made one brings its sliders and says what to do',
      (t) async {
    put(shoot, 'A.JPG', await scene(t));
    final s = await open(t);
    await press(t, LogicalKeyboardKey.keyE);
    await until(t, () => key('photo-edited').evaluate().isNotEmpty, 'a picture');
    await press(t, LogicalKeyboardKey.keyM);
    await tap(t, 'recipe-teeth');
    expect(find.text('Paint over the teeth.'), findsOneWidget);
    expect(editOf(s, 0).areas.single.label, 'Whiter teeth');
    expect(editOf(s, 0).areas.single.value(PhotoAdjust.saturation), -45);
    await see(t, 'section-photo.part.add');
    await see(t, 'recipe-background');
    expect(find.text('Drag a box around what stays sharp.'), findsOneWidget);
    await drag(t, [(.35, .55), (.65, .95)]);
    await until(t, () => editOf(s, 0).areas.length == 2, 'the subject');
    expect(editOf(s, 0).areas.last.inverted, isTrue);
    expect(editOf(s, 0).areas.last.value(PhotoAdjust.blur), 45);
    await close(t);
  });

  testWidgets('editing: a drag is one undo step, a double-click puts it '
      'back, a number can be typed', (t) async {
    putPairs(shoot, 2);
    final s = await open(t);
    await press(t, LogicalKeyboardKey.keyE);
    expect(s.view, PhotoView.edit);
    expect(s.marker.canUndo, isFalse);
    await pull(t, 'adjust-shadows', 40);
    final shadows = editOf(s, 0).value(PhotoAdjust.shadows);
    expect(shadows, inInclusiveRange(20, 60));
    expect(s.draft.value, isNull);
    expect(s.marker.undoName, 'Shadows +${shadows.round()}');
    await pull(t, 'adjust-clarity', -30);
    expect(editOf(s, 0).value(PhotoAdjust.clarity), lessThan(-10));
    await ctrl(t, LogicalKeyboardKey.keyZ);
    expect(editOf(s, 0).value(PhotoAdjust.clarity), 0);
    expect(editOf(s, 0).value(PhotoAdjust.shadows), shadows);

    // Digits in a number are no stars, and letters no commands.
    final number = find.descendant(
        of: key('adjust-saturation'), matching: find.byType(TextField));
    await t.ensureVisible(number);
    await t.pump();
    await t.tap(number);
    await settle(t);
    await t.enterText(number, '12');
    await press(t, LogicalKeyboardKey.digit5);
    await press(t, LogicalKeyboardKey.keyX);
    await t.testTextInput.receiveAction(TextInputAction.done);
    await settle(t);
    expect(editOf(s, 0).value(PhotoAdjust.saturation), 12);
    expect((s.marksOf(s.photos[0]).stars, s.marksOf(s.photos[0]).rejected),
        (0, false));
    await t.tap(number);
    await settle(t);
    await t.enterText(number, 'nonsense');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await settle(t);
    expect(editOf(s, 0).value(PhotoAdjust.saturation), 12);
    await t.tap(number);
    await settle(t);
    await t.enterText(number, '9999');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await settle(t);
    expect(editOf(s, 0).value(PhotoAdjust.saturation), 100);

    await t.tap(number);
    await settle(t);
    await press(t, LogicalKeyboardKey.escape);
    expect(s.view, PhotoView.edit, reason: 'Esc only leaves the number');

    // The keys are back with the page afterwards, also after a slider.
    await pull(t, 'adjust-shadows', 5);
    await press(t, LogicalKeyboardKey.arrowRight);
    expect(s.currentIndex, 1);
    await press(t, LogicalKeyboardKey.arrowLeft);
    expect(s.currentIndex, 0);
    await press(t, LogicalKeyboardKey.digit3);
    expect(s.marksOf(s.photos[0]).stars, 3);

    final name = find.descendant(
        of: key('adjust-shadows'), matching: find.text('Shadows'));
    await t.ensureVisible(name);
    await t.tap(name);
    await t.pump(const Duration(milliseconds: 80));
    await t.tap(name);
    await settle(t);
    expect(editOf(s, 0).value(PhotoAdjust.shadows), 0);

    await tap(t, 'edit-reset');
    expect(editOf(s, 0).isNone, isTrue);
    await ctrl(t, LogicalKeyboardKey.keyZ);
    expect(editOf(s, 0).isNone, isFalse);
    expect(editOf(s, 1).isNone, isTrue, reason: 'only this photo');
    await close(t);
  });

  testWidgets('edits copied to many photos, with and without the crop; one '
      'undo step', (t) async {
    putPairs(shoot, 3);
    put(shoot, 'only.NEF', nefPhoto('only raw'));
    final s = await open(t);
    await ctrl(t, LogicalKeyboardKey.keyV);
    expect(s.marker.canUndo, isFalse, reason: 'nothing copied yet');
    await press(t, LogicalKeyboardKey.keyE);
    await pull(t, 'adjust-shadows', 40);
    await press(t, LogicalKeyboardKey.keyR);
    await until(t, () => key('shape-1:1').evaluate().isNotEmpty, 'the crop');
    await tap(t, 'shape-1:1');
    await press(t, LogicalKeyboardKey.escape);
    expect(s.view, PhotoView.edit, reason: 'first only out of the crop');
    await tap(t, 'edit-copy');
    await press(t, LogicalKeyboardKey.escape);
    expect(s.view, PhotoView.grid);
    final from = editOf(s, 0);
    expect((from.hasLight, from.hasFrame), (true, true));

    await ctrl(t, LogicalKeyboardKey.keyA);
    await ctrl(t, LogicalKeyboardKey.keyV);
    await until(t, () => editOf(s, 2).hasLight, 'pasted');
    expect(editOf(s, 1).withoutFrame, from.withoutFrame);
    expect(editOf(s, 1).hasFrame, isFalse);
    expect(editOf(s, 0), from);
    expect(s.photos[3].title, 'only');
    expect(editOf(s, 3).withoutFrame, from.withoutFrame, reason: 'RAW alone');
    await ctrl(t, LogicalKeyboardKey.keyV, shift: true);
    await until(t, () => editOf(s, 2).hasFrame, 'pasted with the crop');
    await ctrl(t, LogicalKeyboardKey.keyZ);
    expect([for (var i = 0; i < 3; i++) editOf(s, i).hasFrame],
        [true, false, false]);
    await ctrl(t, LogicalKeyboardKey.keyZ);
    expect(editOf(s, 2).isNone, isTrue);
    await close(t);
  });

  testWidgets('the message after copying and pasting covers no button',
      (t) async {
    putPairs(shoot, 3);
    final s = await open(t);
    await press(t, LogicalKeyboardKey.keyE);
    await pull(t, 'adjust-shadows', 40);
    for (final view in [PhotoView.edit, PhotoView.grid]) {
      if (view == PhotoView.grid) await press(t, LogicalKeyboardKey.escape);
      expect(s.view, view);
      for (final item in ['edits-copy', 'edits-paste']) {
        await tap(t, 'mark-more');
        await tap(t, item);
        await t.pump(const Duration(seconds: 1));
        final message = t.getRect(find.descendant(
            of: find.byType(SnackBar), matching: find.byType(Material)).first);
        expect(message.bottom,
            lessThanOrEqualTo(t.getRect(find.byType(PhotoMarkBar)).top));
        if (s.view == PhotoView.edit) {
          expect(message.overlaps(t.getRect(key('edit-save'))), isFalse);
        }
        // And the menu opens while the message is there.
        await tap(t, 'mark-more');
        expect(find.byType(SnackBar), findsOneWidget);
        expect(key('edits-paste'), findsOneWidget);
        await tap(t, 'mark-more');
      }
    }
    await close(t);
  });

  testWidgets('crop: shapes, lock, portrait, turning, straightening, reset',
      (t) async {
    putPairs(shoot, 1);
    final s = await open(t);
    final size = await t.runAsync(() => s.frameOf(s.photos[0].jpeg!));
    double shape() {
      final (w, h) = editOf(s, 0).sizeOf(size!);
      return w / h;
    }

    await press(t, LogicalKeyboardKey.keyE);
    await press(t, LogicalKeyboardKey.keyR);
    await until(t, () => key('photo-crop').evaluate().isNotEmpty &&
        key('shape-1:1').evaluate().isNotEmpty, 'the crop');
    await tap(t, 'shape-16:9');
    expect(shape(), closeTo(16 / 9, .01));
    await tap(t, 'crop-swap');
    expect(shape(), closeTo(9 / 16, .01));
    await tap(t, 'turn-right');
    expect(editOf(s, 0).turns, 1);
    expect(shape(), closeTo(16 / 9, .01));
    await pull(t, 'crop-angle', 30);
    expect(editOf(s, 0).angle, greaterThan(1));
    expect(shape(), closeTo(16 / 9, .02));
    expect(s.marker.undoName, 'Straighten');
    final f = size!.turnedBy(1);
    expect(f.fits(editOf(s, 0).crop!, editOf(s, 0).angle), isTrue,
        reason: 'no empty corners');
    await tap(t, 'crop-reset');
    expect(editOf(s, 0).hasFrame, isFalse);
    await tap(t, 'crop-done');
    expect(key('photo-crop'), findsNothing);
    await close(t);
  });

  testWidgets('saving: asks for the size and the folder, warns about the '
      'originals, changes nothing there', (t) async {
    putPairs(shoot, 2);
    put(shoot, 'only.NEF', nefPhoto('only raw'));
    final seal = sealOf(shoot);
    final s = await open(t);
    await ctrl(t, LogicalKeyboardKey.keyA);
    folders.next = null;
    await ctrl(t, LogicalKeyboardKey.keyS);
    await tap(t, 'save-choose');
    expect(key('save-running'), findsNothing, reason: 'no folder, no saving');

    folders.next = shoot;
    await ctrl(t, LogicalKeyboardKey.keyS);
    await tap(t, 'save-full');
    await tap(t, 'save-choose');
    expect(key('save-among'), findsOneWidget);
    final to = p.join(tmp.path, 'new');
    Directory(to).createSync();
    folders.next = to;
    await tap(t, 'save-among-no');
    await until(t, () => key('save-result').evaluate().isNotEmpty, 'saved');
    // (the RAW is a drawn one, with nothing from a sensor in it)
    expect(find.text('2 of 3 photos saved'), findsOneWidget);
    expect(find.textContaining('cannot edit this kind of RAW'), findsOneWidget);
    await tap(t, 'save-ok');
    expect({for (final f in Directory(to).listSync()) p.basename(f.path)},
        {'DSC_0001-edited.jpg', 'DSC_0002-edited.jpg'});
    expect(sealOf(shoot), seal);
    expect(s.marker.canUndo, isFalse);
    await close(t);
  });

  testWidgets('HDR: the selected photos become one new file', (t) async {
    putPairs(shoot, 3);
    final seal = sealOf(shoot);
    final s = await open(t);
    await go(t, () => s.allDone);
    await tap(t, 'mark-more');
    expect(t.widget<MenuItemButton>(key('edits-hdr')).onPressed, isNull);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    s.selectAll();
    await t.pump();
    await tap(t, 'mark-more');
    await tap(t, 'edits-hdr');
    // The made-up RAW files hold no picture: the JPEGs are taken.
    await until(t, () => key('hdr-picture').evaluate().isNotEmpty, 'the picture');
    expect(find.textContaining('From the JPEGs'), findsOneWidget);
    await t.drag(find.descendant(of: key('hdr-shadows'), matching: find.byType(Slider)),
        const Offset(40, 0));
    await t.pump();
    expect(find.text('+40'), findsNothing);

    final out = Directory(p.join(tmp.path, 'out'))..createSync();
    folders.next = out.path;
    await tap(t, 'hdr-save');
    await tap(t, 'save-full');
    await tap(t, 'save-choose');
    await until(t, () => key('save-result').evaluate().isNotEmpty, 'the new file');
    await tap(t, 'save-ok');
    await until(t, () => key('hdr').evaluate().isEmpty, 'the page');
    expect(out.listSync().map((f) => p.basename(f.path)), ['DSC_0001-HDR.jpg']);
    expect(sealOf(shoot), seal);
    expect(s.marker.canUndo, isFalse);
  });

  testWidgets('put in a video: copies with the edits go into a new project '
      'or one that is there, and the start page gets them', (t) async {
    putPairs(shoot, 2);
    final seal = sealOf(shoot);
    final store = FileProjectStore(p.join(tmp.path, 'projects'));
    await t.runAsync(() => store.create('Holiday'));
    PhotosForVideo? got;
    Future<PhotoSession> page() async {
      got = null;
      t.view
        ..physicalSize = const Size(1280, 800)
        ..devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(ProviderScope(
        key: UniqueKey(),
        overrides: [
          photosSupportedProvider.overrideWithValue(true),
          photoDataDirProvider.overrideWithValue(() async => p.join(tmp.path, 'marks')),
          photoCacheDirProvider.overrideWithValue(() async => p.join(tmp.path, 'small')),
          photoFacesDirProvider.overrideWithValue(() async => p.join(tmp.path, 'faces')),
          recycleBinProvider.overrideWithValue(bin),
          publishServiceProvider.overrideWithValue(folders),
          projectStoreProvider.overrideWith((ref) => store),
        ],
        child: MaterialApp(
          theme: buildAppTheme(),
          home: Builder(
            builder: (context) => TextButton(
              key: const ValueKey('go'),
              onPressed: () async => got = await Navigator.of(context).push(
                  MaterialPageRoute<PhotosForVideo>(
                      builder: (_) => const PhotosScreen())),
              child: const Text('go'),
            ),
          ),
        ),
      ));
      await t.tap(key('go'));
      await until(t, () =>
          find.byType(PhotosScreen).evaluate().isNotEmpty &&
          t.state<PhotosScreenState>(find.byType(PhotosScreen)).session != null,
          'the page');
      final s = session(t);
      await go(t, () => s.openFolder(shoot));
      await until(t, () => s.photos.isNotEmpty, 'the photos');
      await go(t, () => s.allDone);
      await t.pump(const Duration(milliseconds: 400));
      return s;
    }

    var s = await page();
    s.selectAll();
    await go(t, () => s.edit([s.photos.first], 'Crop', (e) => e.withFrame(
        angle: 0, crop: const CropBox(0, 0, .5, 1))));
    await tap(t, 'mark-more');
    await tap(t, 'edits-video');
    await until(t, () => key('video-question').evaluate().isNotEmpty, 'the question');
    expect(find.text('At the end of "Holiday"'), findsOneWidget);
    await tap(t, 'video-shape-portrait9x16');
    await tap(t, 'video-go');
    await until(t, () => got != null, 'the copies');
    final made = (await t.runAsync(() => store.load(got!.projectId)))!;
    expect(made.aspect, CanvasAspect.portrait9x16);
    expect([for (final f in got!.drop.files) f.name],
        ['DSC_0001-video.jpg', 'DSC_0002-video.jpg']);
    for (final f in got!.drop.files) {
      expect(p.dirname(f.path), p.join(store.rootPath, made.id, 'photos'));
      expect(File(f.path).existsSync(), isTrue);
    }

    s = await page();
    await tap(t, 'mark-more');
    await tap(t, 'edits-video');
    await until(t, () => key('video-question').evaluate().isNotEmpty, 'the question');
    await t.tap(find.text('At the end of "Holiday"'));
    await t.pump();
    expect(key('video-shape-portrait9x16'), findsNothing);
    await tap(t, 'video-go');
    await until(t, () => got != null, 'the copy');
    expect((await t.runAsync(() => store.load(got!.projectId)))!.name, 'Holiday');
    expect((await t.runAsync(store.list))!.length, 2);
    expect(sealOf(shoot), seal);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 5));
  });

  testWidgets('keys work with a Russian and a Hebrew keyboard', (t) async {
    putPairs(shoot, 2);
    final s = await open(t);
    // The key of X gives "ч" or "ס" there, the key of U gives "г" or "ו".
    // The test keyboard has no such letters; any other than X and U shows
    // that the place of the key counts.
    await press(t, LogicalKeyboardKey.comma, at: PhysicalKeyboardKey.keyX);
    expect(s.marksOf(s.photos[0]).rejected, isTrue);
    await press(t, LogicalKeyboardKey.semicolon, at: PhysicalKeyboardKey.keyU);
    expect(s.marksOf(s.photos[0]).rejected, isFalse);
    await close(t);
  });

  testWidgets('many photos at once: one undo step', (t) async {
    putPairs(shoot, 4);
    final s = await open(t);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await press(t, LogicalKeyboardKey.keyA);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(find.text('4 photos selected'), findsOneWidget);
    await press(t, LogicalKeyboardKey.digit3);
    await tap(t, 'mark-color-blue');
    expect(starsOf(s), [3, 3, 3, 3]);
    await tap(t, 'photos-undo');
    expect(s.photos.map((f) => s.marksOf(f).color).toSet(), {null});
    expect(starsOf(s), [3, 3, 3, 3]);
    await tap(t, 'photos-undo');
    expect(starsOf(s), [0, 0, 0, 0]);
    await close(t);
  });

  testWidgets('in the large view a key marks only that photo; the next one '
      'follows in the filter', (t) async {
    putPairs(shoot, 3);
    final s = await open(t);
    s.selectAll();
    await press(t, LogicalKeyboardKey.digit2);
    await press(t, LogicalKeyboardKey.enter);
    expect(s.view, PhotoView.one);
    await press(t, LogicalKeyboardKey.digit5);
    expect(starsOf(s).where((n) => n == 5), hasLength(1));
    await press(t, LogicalKeyboardKey.escape);
    expect(s.view, PhotoView.grid);
    await tap(t, 'filter-star-5');
    expect(s.visible, hasLength(1));
    // It leaves the filter: nothing is left to show, nothing breaks.
    await press(t, LogicalKeyboardKey.digit1);
    expect(s.visible, isEmpty);
    expect(find.text('No photo fits'), findsOneWidget);
    await close(t);
  });

  testWidgets('RAW and JPEG side by side: one zoom, and the pick is saved',
      (t) async {
    putPairs(shoot, 2);
    var s = await open(t);
    await press(t, LogicalKeyboardKey.enter);
    await press(t, LogicalKeyboardKey.keyR);
    final panes = t.widgetList<PhotoPane>(find.byType(PhotoPane)).toList();
    expect([for (final x in panes) x.file.kind],
        [PhotoKind.raw, PhotoKind.jpeg]);
    expect(identical(panes[0].zoom, panes[1].zoom), isTrue);
    await press(t, LogicalKeyboardKey.keyZ);
    expect(panes[0].zoom.scale, greaterThan(1));
    expect(s.fileOf(s.photos[0]).kind, PhotoKind.jpeg);
    await tap(t, 'pick-raw');
    await close(t);
    s = await open(t);
    expect(s.marksOf(s.photos[0]).editPick, PhotoKind.raw);
    expect(s.fileOf(s.photos[0]).kind, PhotoKind.raw);
    await close(t);
  });

  testWidgets('a RAW that cannot be edited: shown as the camera made it, '
      'says why, and the JPEG is one click away', (t) async {
    putPairs(shoot, 1);
    final s = await open(t);
    await press(t, LogicalKeyboardKey.keyE);
    await t.tap(find.text('Edit RAW'));
    await until(t, () => key('edit-not-possible').evaluate().isNotEmpty, 'why');
    expect(find.textContaining('Edit the JPEG instead'), findsOneWidget);
    expect(key('adjust-shadows'), findsNothing);
    await press(t, LogicalKeyboardKey.keyR);
    expect(key('photo-crop'), findsNothing);
    await t.tap(find.text('Edit JPEG'));
    await settle(t);
    await pull(t, 'adjust-shadows', 40);
    expect(editOf(s, 0).hasLight, isTrue);
    await close(t);
  });

  testWidgets('two photos compared: marks go to the active side', (t) async {
    putPairs(shoot, 3);
    final s = await open(t);
    await press(t, LogicalKeyboardKey.keyC);
    expect((s.left!.title, s.right!.title), ('DSC_0001', 'DSC_0002'));
    await press(t, LogicalKeyboardKey.digit1);
    await press(t, LogicalKeyboardKey.tab);
    await press(t, LogicalKeyboardKey.digit5);
    expect(starsOf(s), [1, 5, 0]);
    // The arrow changes the active side and never shows one photo twice.
    await press(t, LogicalKeyboardKey.arrowRight);
    await press(t, LogicalKeyboardKey.arrowLeft);
    await press(t, LogicalKeyboardKey.arrowLeft);
    expect((s.left!.title, s.right!.title), ('DSC_0001', 'DSC_0002'));
    await close(t);
  });

  testWidgets('rejects: marking and No move nothing, Yes moves exactly the '
      'listed files', (t) async {
    putPairs(shoot, 3);
    final seal = sealOf(shoot);
    final s = await open(t);
    expect(key('photos-move-rejects'), findsNothing);
    await press(t, LogicalKeyboardKey.keyX);
    expect(sealOf(shoot), seal);
    await tap(t, 'photos-move-rejects');
    expect(find.textContaining('You rejected 1 photo'), findsOneWidget);
    expect(find.textContaining('2 files'), findsWidgets);
    await tap(t, 'reject-no');
    expect(bin.asked, isEmpty);
    expect(sealOf(shoot), seal);
    await tap(t, 'photos-move-rejects');
    await tap(t, 'reject-yes');
    await until(t, () => s.photos.length == 2, 'the move');
    expect(bin.asked.map(p.basename).toSet(), {'DSC_0001.JPG', 'DSC_0001.NEF'});
    expect(sealOf(shoot),
        {...seal}..removeWhere((name, _) => name.startsWith('DSC_0001')));
    await close(t);
  });

  testWidgets('a drive without a Recycle Bin: says why, moves nothing',
      (t) async {
    putPairs(shoot, 1);
    final seal = sealOf(shoot);
    bin.refuse = 'This drive has no Recycle Bin.';
    await open(t);
    await press(t, LogicalKeyboardKey.keyX);
    await tap(t, 'photos-move-rejects');
    expect(find.text('This drive has no Recycle Bin.'), findsOneWidget);
    expect(key('reject-yes'), findsNothing);
    expect(bin.asked, isEmpty);
    expect(sealOf(shoot), seal);
    await t.tap(find.byType(FilledButton).last);
    await settle(t);
    await close(t);
  });

  testWidgets('a folder that was renamed: found again by its content, also '
      'when files got new names', (t) async {
    putPairs(shoot, 3);
    var s = await open(t);
    await press(t, LogicalKeyboardKey.digit5);
    await close(t);
    final moved = p.join(tmp.path, 'Other name');
    Directory(shoot).renameSync(moved);
    for (final e in ['JPG', 'NEF']) {
      File(p.join(moved, 'DSC_0001.$e')).renameSync(p.join(moved, 'Best.$e'));
    }
    s = await open(t, folder: false);
    await until(t, () => s.lostFolders.isNotEmpty, 'the lost folder');
    expect(find.textContaining('Where is it now?'), findsOneWidget);
    folders.next = moved;
    await t.tap(find.textContaining('Where is it now?'));
    await until(t, () => s.photos.isNotEmpty &&
        s.photos.any((f) => s.marksOf(f).stars == 5), 'the marks');
    expect({for (final f in s.photos) f.title: s.marksOf(f).stars},
        {'Best': 5, 'DSC_0002': 0, 'DSC_0003': 0});
    expect(s.marker.folders.single.path, moved);
    await close(t);
  });

  testWidgets('the folder goes away while it is open, and comes back',
      (t) async {
    putPairs(shoot, 2);
    final s = await open(t);
    await press(t, LogicalKeyboardKey.digit5);
    final away = p.join(tmp.path, 'unplugged');
    Directory(shoot).renameSync(away);
    await press(t, LogicalKeyboardKey.arrowRight);
    await press(t, LogicalKeyboardKey.enter);
    await settle(t);
    expect(t.takeException(), isNull);
    await press(t, LogicalKeyboardKey.f5);
    await until(t, () => s.folderProblem != null, 'the note');
    await settle(t);
    expect(find.textContaining('Your marks are safe'), findsOneWidget);
    Directory(away).renameSync(shoot);
    await go(t, s.reload);
    await settle(t);
    expect(starsOf(s), [5, 0]);
    await close(t);
  });

  group('files change while the folder is open:', () {
    /// Another photo under the name of DSC_000[n].JPG.
    void swap(int n) => put(shoot, 'DSC_000$n.JPG',
        jpegPhoto('another photo, and a longer one', taken: '2020:01:01 01:01:01'));

    testWidgets('a photo swapped for another gets no stars and no edits of '
        'the old one, and nothing meant for the old one', (t) async {
      for (var i = 1; i <= 3; i++) {
        put(shoot, 'DSC_000$i.JPG',
            jpegPhoto('jpeg $i', taken: '2025:06:01 10:20:3$i'));
      }
      final s = await open(t);
      await press(t, LogicalKeyboardKey.digit5);
      await go(t, () => s.edit([s.photos.first], 'Shadows',
          (e) => e.withValue(PhotoAdjust.shadows, 60)));
      final old = s.photos.first;
      await press(t, LogicalKeyboardKey.enter);
      expect(s.view, PhotoView.one);

      swap(1);
      // Stars for what is on the screen, before the page knew.
      await press(t, LogicalKeyboardKey.digit2);
      await until(t, () => !identical(s.photos.first, old), 'the new one');
      await go(t, () => s.allDone);
      await settle(t);
      expect(find.textContaining('changed outside ClipForge'), findsOneWidget);
      expect(s.marksOf(s.photos.first).isEmpty, isTrue);
      expect(s.editsOf(s.photos.first).isNone, isTrue);
      // The old marks are kept, as they were.
      expect(s.marker.records.map((r) => r.marks.stars), [5]);

      // Now they are for the new one.
      await press(t, LogicalKeyboardKey.digit3);
      expect(starsOf(s), [3, 0, 0]);
      expect(s.marker.records.map((r) => r.marks.stars).toSet(), {5, 3});
      await close(t);
    });

    testWidgets('it is noticed without a click, and what did not change is '
        'not read again', (t) async {
      putPairs(shoot, 3);
      final s = await open(t);
      final [_, second, third] = s.photos;
      swap(1);
      put(shoot, 'New.JPG', jpegPhoto('new'));
      File(p.join(shoot, 'DSC_0003.JPG')).deleteSync();
      File(p.join(shoot, 'DSC_0003.NEF')).deleteSync();
      await until(t, () => s.photos.any((f) => f.title == 'New'), 'the new one');
      expect(s.photos.map((f) => f.title), ['DSC_0001', 'DSC_0002', 'New']);
      expect(identical(s.photos[1], second), isTrue);
      expect(find.textContaining('${third.title} is not in the folder'), findsOneWidget);
      await close(t);
    });

    testWidgets('a deleted photo leaves the grid, the large view and Compare, '
        'and is said to be gone', (t) async {
      putPairs(shoot, 4);
      final s = await open(t);
      void delete(int n) {
        for (final e in ['JPG', 'NEF']) {
          File(p.join(shoot, 'DSC_000$n.$e')).deleteSync();
        }
      }

      delete(1);
      s.showOne(s.photos.first);
      await until(t, () => s.photos.length == 3, 'the look');
      await settle(t);
      expect(find.text('DSC_0001 is not in the folder any more.'), findsOneWidget);
      expect(s.current!.title, 'DSC_0002');

      s.compare();
      delete(3);
      await until(t, () => s.photos.length == 2, 'the look');
      await settle(t);
      expect(s.view, PhotoView.one);
      expect(find.text('DSC_0003 is not in the folder any more.'), findsOneWidget);

      await press(t, LogicalKeyboardKey.keyE);
      expect(s.view, PhotoView.edit);
      delete(2);
      await until(t, () => s.photos.length == 1, 'the look');
      expect(s.view, PhotoView.one, reason: 'the next one is not edited by chance');
      await close(t);
    });

    testWidgets('the drive is taken out and put in again', (t) async {
      putPairs(shoot, 2);
      final s = await open(t);
      await press(t, LogicalKeyboardKey.digit5);
      final away = p.join(tmp.path, 'unplugged');
      Directory(shoot).renameSync(away);
      await until(t, () => s.folderProblem != null, 'the note');
      Directory(away).renameSync(shoot);
      await until(t, () => s.photos.length == 2, 'the photos');
      await go(t, () => s.allDone);
      expect(starsOf(s), [5, 0]);
      await close(t);
    });

    testWidgets('a photo that cannot be shown has no Edit and no Save',
        (t) async {
      put(shoot, 'A.JPG', jpegPhoto('a'));
      put(shoot, 'Bad.JPG', 'no photo at all'.codeUnits);
      put(shoot, 'Empty.JPG', const []);
      // Begins like a photo; only showing it tells.
      put(shoot, 'Torn.JPG', jpegPhoto('t').sublist(0, 400));
      final s = await open(t);
      for (final (i, can) in [true, false, false, false].indexed) {
        s.showOne(s.photos[i]);
        await settle(t);
        await until(t, () => s.canShow(s.photos[i]) == can, 'photo $i');
        await t.pump();
        expect(t.widget<TextButton>(key('photos-edit')).onPressed,
            can ? isNotNull : isNull);
        await tap(t, 'mark-more');
        expect(t.widget<MenuItemButton>(key('edits-video')).onPressed,
            can ? isNotNull : isNull, reason: 'photo $i');
        expect(t.widget<FilledButton>(key('mark-save')).onPressed,
            can ? isNotNull : isNull, reason: 'photo $i');
        await tap(t, 'mark-more');
        await press(t, LogicalKeyboardKey.keyE);
        expect(s.view, can ? PhotoView.edit : PhotoView.one);
        await ctrl(t, LogicalKeyboardKey.keyS);
        expect(key('save-question'), can ? findsOneWidget : findsNothing);
        if (can) await t.tap(find.text('Cancel'));
        await settle(t);
      }
      await close(t);
    });

    testWidgets('the RAW of an edited pair is deleted: the JPEG does not get '
        'its edits by itself', (t) async {
      putPairs(shoot, 1);
      final s = await open(t);
      final raw = File(p.join(shoot, 'DSC_0001.NEF'));
      final bytes = raw.readAsBytesSync(), time = raw.lastModifiedSync();
      await go(t, () => s.mark(s.photos, 'RAW', (m) => m.withEditPick(PhotoKind.raw)));
      await go(t, () => s.edit(s.photos, 'Shadows',
          (e) => e.withValue(PhotoAdjust.shadows, 60)));
      raw.deleteSync();
      await until(t, () => !s.photos.single.isPair, 'the look');
      await go(t, () => s.allDone);
      expect(s.editsOf(s.photos.single).isNone, isTrue);
      s.showOne(s.photos.single);
      await settle(t);
      expect(find.textContaining('You edited the RAW file'), findsOneWidget);

      // The RAW is back: so are its edits.
      raw
        ..writeAsBytesSync(bytes)
        ..setLastModifiedSync(time);
      await until(t, () => s.photos.single.isPair, 'the look');
      await settle(t);
      expect(s.editsOf(s.photos.single).value(PhotoAdjust.shadows), 60);
      expect(key('edits-left'), findsNothing);

      // Gone again, and the user wants them on the JPEG.
      raw.deleteSync();
      await until(t, () => !s.photos.single.isPair, 'the look');
      await settle(t);
      await tap(t, 'edits-left-use');
      expect(s.editsOf(s.photos.single).value(PhotoAdjust.shadows), 60);
      expect(key('edits-left'), findsNothing);
      await ctrl(t, LogicalKeyboardKey.keyZ);
      expect(key('edits-left'), findsOneWidget);

      // Or starts anew.
      await go(t, () => s.edit(s.photos, 'Contrast',
          (e) => e.withValue(PhotoAdjust.contrast, 10)));
      expect(s.editsOf(s.photos.single).value(PhotoAdjust.shadows), 0);
      expect(s.editsOf(s.photos.single).value(PhotoAdjust.contrast), 10);
      await close(t);
    });

    testWidgets('Undo right after the Recycle Bin says how to get the photo '
        'back; restored, it has its marks', (t) async {
      putPairs(shoot, 2);
      final s = await open(t);
      await press(t, LogicalKeyboardKey.digit4);
      await press(t, LogicalKeyboardKey.keyX);
      await tap(t, 'photos-move-rejects');
      await tap(t, 'reject-yes');
      await until(t, () => s.photos.length == 1, 'the move');
      await go(t, () => s.allDone);
      await ctrl(t, LogicalKeyboardKey.keyZ);
      expect(find.textContaining('Undo cannot bring files back'), findsOneWidget);
      expect(s.marker.undoName, 'Reject', reason: 'nothing was taken back');
      for (final f in Directory(bin.dir).listSync().cast<File>()) {
        f.renameSync(p.join(shoot, 'DSC_0001${p.extension(f.path)}'));
      }
      await until(t, () => s.photos.length == 2, 'the look');
      await go(t, () => s.allDone);
      expect(s.marksOf(s.photos.first).rejected, isTrue);
      expect(starsOf(s), [4, 0]);
      await ctrl(t, LogicalKeyboardKey.keyZ);
      expect(s.marksOf(s.photos.first).rejected, isFalse);
      await close(t);
    });

    testWidgets('Undo for a photo that is not here says so', (t) async {
      putPairs(shoot, 2);
      final s = await open(t);
      await press(t, LogicalKeyboardKey.digit4);
      for (final e in ['JPG', 'NEF']) {
        File(p.join(shoot, 'DSC_0001.$e')).deleteSync();
      }
      await until(t, () => s.photos.length == 1, 'the look');
      await ctrl(t, LogicalKeyboardKey.keyZ);
      expect(find.text('Taken back: 4 stars. That photo is not in this folder now.'),
          findsOneWidget);
      await close(t);
    });
  });

  group('while photos are saved:', () {
    Future<(PhotoSession, String)> saving(WidgetTester t, int photos) async {
      for (var i = 10; i < 10 + photos; i++) {
        put(shoot, 'P$i.JPG', jpegPhoto('photo $i'));
      }
      final s = await open(t);
      final to = p.join(tmp.path, 'new');
      Directory(to).createSync();
      folders.next = to;
      await ctrl(t, LogicalKeyboardKey.keyA);
      await ctrl(t, LogicalKeyboardKey.keyS);
      await tap(t, 'save-full');
      await t.tap(key('save-choose'));
      await until(t, () => key('save-running').evaluate().isNotEmpty, 'saving');
      return (s, to);
    }

    List<String> made(String to) =>
        [for (final f in Directory(to).listSync()) p.basename(f.path)];

    testWidgets('Stop does not wait for the photo that is being made, and '
        'leaves no half file', (t) async {
      final (_, to) = await saving(t, 30);
      await t.tap(key('save-stop'));
      // Not one turn for the engine.
      for (var i = 0; i < 20 && key('save-running').evaluate().isNotEmpty; i++) {
        await t.pump(const Duration(milliseconds: 20));
      }
      await until(t, () => key('save-result').evaluate().isNotEmpty, 'the end');
      expect(find.text('You stopped it.'), findsOneWidget);
      await tap(t, 'save-ok');
      final n = made(to).length;
      expect(n, lessThan(30));
      expect(made(to).where((f) => !f.endsWith('.jpg')), isEmpty);
      await t.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
      await t.pump();
      expect(made(to), hasLength(n), reason: 'nothing comes later');
      await close(t);
    });

    testWidgets('closing the app asks first', (t) async {
      final (_, to) = await saving(t, 30);
      Future<AppExitResponse> ask() => t.binding.handleRequestAppExit();
      var answer = ask();
      await t.pump();
      expect(find.text('Close ClipForge while it is saving?'), findsOneWidget);
      expect(find.textContaining('of 30 photos are saved'), findsOneWidget);
      await t.tap(key('save-close-no'));
      await t.pump();
      expect(await answer, AppExitResponse.cancel);
      expect(key('save-running'), findsOneWidget);
      expect(key('save-stop'), findsOneWidget);

      answer = ask();
      await t.pump();
      await t.tap(key('save-close-yes'));
      AppExitResponse? said;
      unawaited(answer.then((v) => said = v));
      await until(t, () => said != null, 'the answer');
      expect(said, AppExitResponse.exit);
      expect(made(to).length, lessThan(30));
      expect(made(to).where((f) => !f.endsWith('.jpg')), isEmpty);
      await settle(t);
      await tap(t, 'save-ok');
      await close(t);
    });

    testWidgets('the last photo is saved while the question is open: the app '
        'stays, with the result', (t) async {
      await saving(t, 2);
      final answer = t.binding.handleRequestAppExit();
      AppExitResponse? said;
      unawaited(answer.then((v) => said = v));
      await until(t, () => key('save-result').evaluate().isNotEmpty, 'the end');
      expect(said, AppExitResponse.cancel);
      expect(find.text('2 photos saved'), findsOneWidget);
      await tap(t, 'save-ok');
      await close(t);
    });
  });

  testWidgets('marks that cannot be saved: says so and keeps them',
      (t) async {
    putPairs(shoot, 1);
    final s = await open(t);
    // Folders where the files belong: nothing can be written there.
    final marks = p.join(tmp.path, 'marks');
    await go(t, s.finish);
    for (final f in Directory(marks).listSync()) {
      if (f is File && p.basename(f.path).startsWith('photos')) f.deleteSync();
    }
    Directory(p.join(marks, 'photos.json', 'x')).createSync(recursive: true);
    await press(t, LogicalKeyboardKey.digit5);
    await go(t, s.finish);
    await settle(t);
    expect(key('photos-not-saved'), findsOneWidget);
    Directory(p.join(marks, 'photos.json')).deleteSync(recursive: true);
    await go(t, s.finish);
    await settle(t);
    expect(key('photos-not-saved'), findsNothing);
    expect(starsOf(s), [5]);
    await close(t);
  });

  testWidgets('the decoder turns pictures the right way up', (t) async {
    // The drawn picture: red on the left, light blue on the right.
    Future<(int, int, Color, Color)> look(int orientation, int side) async {
      final image = await decodePhoto(
          jpegPhoto('x', orientation: orientation), side);
      final d = (await image.toByteData())!;
      Color at(int x, int y) {
        final i = (y * image.width + x) * 4;
        return Color.fromARGB(
            255, d.getUint8(i), d.getUint8(i + 1), d.getUint8(i + 2));
      }

      final w = image.width, h = image.height;
      return w > h
          ? (w, h, at(8, h * 3 ~/ 4), at(w - 8, h * 3 ~/ 4))
          : (w, h, at(w * 3 ~/ 4, 8), at(w * 3 ~/ 4, h - 8));
    }

    bool red(Color c) => c.r > .8 && c.g < .2 && c.b < .2;
    bool cyan(Color c) => c.r < .2 && c.g > .8 && c.b > .8;
    await t.runAsync(() async {
      for (final side in [0, 400]) {
        final n = side == 0 ? 2400 : 400, m = side == 0 ? 1600 : 266;
        for (final (o, w, h, redFirst) in [
          (1, n, m, true),
          (3, n, m, false),
          (6, m, n, true),
          (8, m, n, false),
        ]) {
          final (gw, gh, first, last) = await look(o, side);
          expect((gw, gh), (w, h), reason: 'way $o, side $side');
          expect(red(first), redFirst, reason: 'way $o, side $side');
          expect(cyan(first), !redFirst, reason: 'way $o, side $side');
          expect(red(last), !redFirst, reason: 'way $o, side $side');
        }
      }
    });
  });

  group('the page explains itself (after build 167):', () {
    /// As on Windows, with the menu bar in the window.
    Future<void> onWindows(Future<void> Function() body) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        await body();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    }

    List<String> menus(WidgetTester t) => [
          for (final m in t
              .widget<MenuBar>(find.byType(MenuBar))
              .children
              .cast<SubmenuButton>())
            (m.child! as Text).data!,
        ];
    VoidCallback? item(WidgetTester t, String id) =>
        t.widget<MenuItemButton>(key('menu-$id')).onPressed;

    testWidgets('skin, teeth, eyes and background are one click, and what '
        'they do comes first', (t) => onWindows(() async {
      put(shoot, 'A.JPG', await scene(t));
      Finder slider(String of) => find.descendant(
          of: key('area-adjust-$of'), matching: find.byType(Slider));
      final fakes = Fakes();
      final s = await open(t, fakes: fakes, size: const Size(1280, 720));
      await press(t, LogicalKeyboardKey.keyE);
      await until(t, () => key('photo-edited').evaluate().isNotEmpty, 'a picture');
      for (final r in ['skin', 'teeth', 'eyes', 'background']) {
        expect(key('edit-recipe-$r').hitTestable(), findsOneWidget);
      }
      await fakes.screenshot(t, 'photos167-edit');
      for (final g in ['Used most', 'Light', 'Color', 'Detail']) {
        expect(key('section-photo.$g').hitTestable(), findsOneWidget,
            reason: '$g is on the screen of a small window');
      }
      await tap(t, 'edit-recipe-background');
      expect(find.text('Drag a box around what stays sharp.'), findsOneWidget);
      await drag(t, [(.35, .55), (.65, .95)]);
      await until(t, () => editOf(s, 0).areas.length == 1, 'the subject');
      await settle(t);
      await fakes.screenshot(t, 'photos167-blur');
      expect(slider('blur').hitTestable(), findsOneWidget);
      expect(key('area-adjust-exposure'), findsNothing);
      expect(key('section-dot-photo.part.more'), findsNothing);
      final top = t.getTopLeft(key('area-adjust-blur')).dy;
      expect(top, lessThan(t.getTopLeft(key('brush-add')).dy));
      // The rest is under More; a changed one shows the dot when it folds.
      await see(t, 'section-photo.part.more');
      await pull(t, 'area-adjust-shadows', 30);
      await fakes.screenshot(t, 'photos167-blur-more');
      await see(t, 'section-photo.part.more');
      expect(key('section-dot-photo.part.more'), findsOneWidget);
      // Once more from the main panel: the same one, not a second.
      await press(t, LogicalKeyboardKey.escape);
      await press(t, LogicalKeyboardKey.escape);
      await tap(t, 'edit-recipe-background');
      expect(editOf(s, 0).areas, hasLength(1));
      expect(slider('blur').hitTestable(), findsOneWidget);
      // Skin: its own two.
      await press(t, LogicalKeyboardKey.escape);
      await press(t, LogicalKeyboardKey.escape);
      await tap(t, 'edit-recipe-skin');
      for (final v in ['texture', 'clarity']) {
        expect(slider(v).hitTestable(), findsOneWidget);
      }
      await fakes.screenshot(t, 'photos167-skin');
      await close(t);
    }));

    testWidgets('groups of sliders fold, show a dot, and have one order',
        (t) async {
      put(shoot, 'A.JPG', await scene(t));
      final s = await open(t, size: const Size(1280, 720));
      await press(t, LogicalKeyboardKey.keyE);
      await until(t, () => key('photo-edited').evaluate().isNotEmpty, 'a picture');
      expect(key('adjust-exposure'), findsNothing);
      await tap(t, 'section-photo.Light');
      await pull(t, 'adjust-exposure', 20);
      final bar = t.widget<Scrollbar>(find.descendant(
          of: key('edit-sliders'), matching: find.byType(Scrollbar)));
      expect(bar.thumbVisibility, isTrue);
      expect(bar.controller!.position.maxScrollExtent, greaterThan(0));
      await see(t, 'section-photo.Light');
      expect(key('section-dot-photo.Light'), findsOneWidget);
      expect(key('section-dot-photo.Color'), findsNothing);
      expect(s.photos, hasLength(1));
      await close(t);
      // The same groups in the same order for a part.
      final whole = [for (final (n, g) in kAdjustGroups) (n, g)];
      final part = [for (final (n, g) in kAreaGroups) (n, g)];
      for (final (i, (name, group)) in whole.indexed) {
        expect(part[i].$1, name);
        expect(part[i].$2.where(group.contains),
            group.where((a) => a != PhotoAdjust.vibrance));
      }
    });

    testWidgets('the menus are those of photos, and Undo works in them',
        (t) => onWindows(() async {
      putPairs(shoot, 3);
      final fakes = Fakes();
      final s = await open(t, fakes: fakes, size: const Size(1280, 720));
      expect(menus(t), ['File', 'Edit', 'Photo', 'Mark', 'View', 'Help']);
      Future<void> menu(String name) async {
        await t.tap(find.descendant(
            of: find.byType(MenuBar), matching: find.text(name)).first);
        await settle(t);
      }

      await menu('Edit');
      expect(item(t, 'photo-undo'), isNull);
      await menu('Edit');
      await menu('Mark');
      await fakes.screenshot(t, 'photos167-menu');
      await tap(t, 'menu-photo-stars-4');
      expect(starsOf(s), [4, 0, 0]);
      await menu('Edit');
      expect(find.text('Undo: 4 stars'), findsOneWidget);
      await tap(t, 'menu-photo-undo');
      expect(starsOf(s), [0, 0, 0]);
      // From the grid right into a tool.
      await menu('Photo');
      await tap(t, 'menu-photo-crop');
      expect(s.view, PhotoView.edit);
      expect(key('crop-reset').evaluate().isNotEmpty ||
          find.byType(PhotoCropper).evaluate().isNotEmpty, isTrue);
      await press(t, LogicalKeyboardKey.escape);
      await press(t, LogicalKeyboardKey.escape);
      // Ctrl+O opens a folder here, not a project file.
      folders.next = null;
      await ctrl(t, LogicalKeyboardKey.keyO);
      expect(s.folder, isNotNull);
      await close(t);
      expect(appMenu.photos, isNull, reason: 'gone with the page');
    }));

    test('a Mac says the keys in the name and leaves them to the page', () {
      final tree = photoMenus(null, _nothing, platform: TargetPlatform.macOS);
      for (final m in tree) {
        for (final n in m.children!) {
          expect(n.shortcut, isNull, reason: n.label);
        }
      }
      expect(tree.first.children!.first.label, 'Open folder… (Cmd+O)');
      expect(tree.first.children!.first.onSelected, isNotNull);
      // No folder is open: everything else says so.
      expect(tree[2].children!.first.label, 'Edit (open a folder first)');
    });

    testWidgets('the two rows are named and look different; Edit, Save and '
        'More are buttons', (t) => onWindows(() async {
      putPairs(shoot, 6);
      final fakes = Fakes();
      final s = await open(t, fakes: fakes, size: const Size(1280, 720));
      expect(find.text('Show only'), findsOneWidget);
      expect(find.text('Mark this photo'), findsOneWidget);
      for (final k in ['mark-edit', 'mark-save', 'mark-more']) {
        expect(key(k).hitTestable(), findsOneWidget);
      }
      await tap(t, 'mark-star-3');
      await tap(t, 'filter-star-2');
      expect(s.visible, hasLength(1));
      final marked = t.widget<Icon>(find.descendant(
          of: key('mark-star-1'), matching: find.byType(Icon)));
      final shown = t.widget<Icon>(find.descendant(
          of: key('filter-star-1'), matching: find.byType(Icon)));
      expect(shown.color, isNot(marked.color));
      expect(shown.size, lessThan(marked.size!));
      await fakes.screenshot(t, 'photos167-grid');
      await tap(t, 'filter-clear');
      await ctrl(t, LogicalKeyboardKey.keyA);
      expect(find.text('Mark these photos'), findsOneWidget);
      await tap(t, 'filter-rejected');
      for (final (v, n) in [('shown', 2), ('hidden', 1), ('only these', 1)]) {
        expect(find.text('Rejected: $v'), findsAtLeastNWidgets(n > 1 ? 1 : n));
      }
      await t.tap(find.text('Rejected: only these').last);
      await settle(t);
      expect(s.visible, isEmpty);
      await tap(t, 'filter-clear');
      s.click(s.photos.first);
      await settle(t);
      await tap(t, 'mark-edit');
      expect(s.view, PhotoView.edit);
      await close(t);
    }));

    testWidgets('the lists at the left fold, and say when they filter',
        (t) => onWindows(() async {
      putPairs(shoot, 2);
      final fakes = Fakes();
      final s = await open(t, fakes: fakes, size: const Size(1280, 720));
      expect(find.text('Find faces'), findsOneWidget);
      final label = key('label Print');
      expect(label, findsOneWidget);
      final before = t.getTopLeft(label).dy;
      for (final name in ['Folders', 'Albums', 'People']) {
        await t.tap(find.text(name).first);
        await settle(t);
      }
      expect(t.getTopLeft(label).dy, lessThan(before));
      expect(find.text('Find faces'), findsOneWidget, reason: 'also folded');
      await tap(t, 'label Print');
      expect(s.filter.labels, hasLength(1));
      await t.tap(find.text('Labels').first);
      await settle(t);
      expect(label, findsNothing);
      expect(key('section-dot-photos.labels'), findsOneWidget);
      await fakes.screenshot(t, 'photos167-folded');
      await close(t);
    }));
  });

  testWidgets('the Start row has Photos unless it is turned off, and '
      'only on Windows and Macs', (t) async {
    useScreen(t, desktop);
    for (final (on, supported) in [
      (false, true),
      (true, false),
      (true, true),
    ]) {
      final fakes = Fakes();
      if (!on) fakes.prefs.flags.add('photosOff');
      await t.pumpWidget(KeyedSubtree(
        key: UniqueKey(),
        child: fakes.app(ProviderScope(
          overrides: [photosSupportedProvider.overrideWithValue(supported)],
          child: const HomeScreen(),
        )),
      ));
      await t.pumpAndSettle();
      expect(key('start-photos'), on && supported ? findsOneWidget : findsNothing,
          reason: 'on: $on, supported: $supported');
    }
  });
}
