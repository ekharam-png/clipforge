// The Photos page in the REAL app, from the setting to the Recycle Bin,
// with screenshots, and the measured times.
//
//   CLIPFORGE_SRC=$PWD PHOTOS_OUT=/tmp/photos LIBGL_ALWAYS_SOFTWARE=1 \
//     xvfb-run -a -s "-screen 0 1440x900x24" \
//     flutter test integration_test/photos_app_test.dart -d linux
//
// PHOTOS_OUT: screenshots (never of a person: drawn pictures and the
// samples of tool/photos/get_samples.py) and times.txt.
// PHOTOS_MANY: how many photos the speed part has (default 400).

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:clipforge/core/perf_log.dart';
import 'package:clipforge/core/photos/photo_edit.dart';
import 'package:clipforge/core/photos/photo_library.dart';
import 'package:clipforge/core/photos/photo_scan.dart';
import 'package:clipforge/media/photos/photo_info.dart';
import 'package:clipforge/core/model/project.dart';
import 'package:clipforge/core/storage/project_store.dart';
import 'package:clipforge/ui/app_prefs.dart';
import 'package:clipforge/core/build_info.dart';
import 'package:clipforge/ui/editor/editor_screen.dart';
import 'package:clipforge/ui/services.dart';
import 'package:clipforge/ui/photos/copied_look.dart';
import 'package:clipforge/media/photos/photo_engine.dart';
import 'package:clipforge/ui/photos/photo_grid.dart';
import 'package:clipforge/ui/photos/photo_pane.dart';
import 'package:clipforge/ui/photos/photo_session.dart';
import 'package:clipforge/ui/photos/photos_screen.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;

import '../test/photos/photo_samples.dart';
import '../test/photos/photo_support.dart';
import 'photos_support.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  final shotKey = GlobalKey();
  late Directory tmp;
  final out = Directory(env('PHOTOS_OUT',
      p.join(Directory.systemTemp.path, 'clipforge-photos')))
    ..createSync(recursive: true);
  void time(String line) {
    debugPrint('PHOTOS: $line');
    // Added to: some of these tests run on their own afterwards.
    File(p.join(out.path, 'times.txt'))
        .writeAsStringSync('$line\n', mode: FileMode.append);
  }

  setUp(() => tmp = Directory(Directory.systemTemp
      .createTempSync('cf photos app ')
      .resolveSymbolicLinksSync()));
  tearDown(() async {
    for (var i = 0; i < 10; i++) {
      try {
        tmp.deleteSync(recursive: true);
        return;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
    }
  });

  Future<void> wait(WidgetTester t, int ms) async {
    final end = DateTime.now().add(Duration(milliseconds: ms));
    do {
      await t.pump(const Duration(milliseconds: 16));
      await Future<void>.delayed(const Duration(milliseconds: 5));
    } while (DateTime.now().isBefore(end));
  }

  Future<void> until(WidgetTester t, bool Function() ok, String what,
      {int seconds = 30}) async {
    final end = DateTime.now().add(Duration(seconds: seconds));
    while (!ok()) {
      if (DateTime.now().isAfter(end)) fail('waited too long for: $what');
      await t.pump(const Duration(milliseconds: 4));
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
  }

  Future<void> shot(WidgetTester t, String name) async {
    await wait(t, 450);
    final box = shotKey.currentContext!.findRenderObject()!
        as RenderRepaintBoundary;
    final image = await box.toImage(pixelRatio: 2);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    File(p.join(out.path, '$name.png'))
        .writeAsBytesSync(png!.buffer.asUint8List());
    image.dispose();
  }

  /// What the edited picture on the screen was drawn with.
  PhotoEdit? drawnIn(WidgetTester t, PhotoFile file) {
    final pane = find.byType(PhotoPane);
    if (pane.evaluate().isEmpty) return null;
    return t.state<PhotoPaneState>(pane.first).drawnEdit(file);
  }

  Finder key(String k) => find.byKey(ValueKey(k));
  Future<void> tap(WidgetTester t, Finder f) async {
    // (A menu row with a check box passes its key on to its inside.)
    expect(f, findsAtLeast(1));
    // (Not while its page is still sliding in.)
    for (var i = 0; i < 100 && f.hitTestable().evaluate().isEmpty; i++) {
      await wait(t, 50);
    }
    await t.tap(f.first);
    await wait(t, 350);
  }

  PhotosScreenState screen(WidgetTester t) =>
      t.state<PhotosScreenState>(find.byType(PhotosScreen));
  PhotoSession session(WidgetTester t) => screen(t).session!;
  Future<void> press(WidgetTester t, LogicalKeyboardKey k) async {
    await t.sendKeyEvent(k);
    await wait(t, 120);
  }

  /// Every tile on the screen shows its picture.
  bool gridFilled(WidgetTester t) {
    final tiles = find.byType(PhotoTile).evaluate().length;
    if (tiles == 0) return false;
    final ready = find
        .descendant(of: find.byType(PhotoTile), matching: find.byType(RawImage))
        .evaluate()
        .where((e) => (e.widget as RawImage).image != null)
        .length;
    final broken = find
        .descendant(
            of: find.byType(PhotoTile),
            matching: find.byIcon(Icons.broken_image_outlined))
        .evaluate()
        .length;
    return ready + broken >= tiles;
  }

  MemoryAppPrefs prefs() => MemoryAppPrefs.settled(BuildInfo.current.version);

  Future<void> start(WidgetTester t, Widget app) async {
    // PHOTOS_SIZE=1028x749: the window of the Windows build machine.
    final size = env('PHOTOS_SIZE', '').split('x');
    if (size.length == 2) {
      await binding.setSurfaceSize(
          Size(double.parse(size[0]), double.parse(size[1])));
    }
    await t.pumpWidget(RepaintBoundary(key: shotKey, child: app));
    await wait(t, 900);
  }

  testWidgets('the whole path', (t) async {
    final shoot = p.join(tmp.path, 'Свадьба Anna & Tom');
    putPairs(shoot, 5);
    // Told apart by eye: turned, small, none, alone, broken.
    put(shoot, 'P_01 turned.JPG', jpegPhoto('turned', orientation: 6));
    put(shoot, 'P_01 turned.NEF', nefPhoto('turned', orientation: 6));
    put(shoot, 'P_02 small inside.NEF', nefPhoto('small', picture: drawnSmall));
    put(shoot, 'P_03 none inside.NEF', nefPhoto('none', noPicture: true));
    put(shoot, 'P_04 empty.JPG', []);
    final cut = jpegPhoto('cut');
    put(shoot, 'P_05 cut off.JPG', cut.sublist(0, cut.length ~/ 2));
    put(shoot, 'P_06 text.JPG', 'not a photo at all'.codeUnits);
    put(shoot, 'חתונה 1.JPG', jpegPhoto('hebrew'));
    put(p.join(shoot, 'second card'), 'DSC_0001.JPG', jpegPhoto('second'));
    final samples = putSamples(shoot);
    var seal = sealOf(shoot);
    final settings = prefs();
    final folders = NextFolder()..next = shoot;
    final bin = FolderBin(p.join(tmp.path, 'bin'));
    Widget app(String run) => photosApp(
        key: ValueKey(run), root: tmp.path, prefs: settings, bin: bin,
        folders: folders);

    // There from the start; Settings can turn it off.
    await start(t, app('first'));
    expect(key('start-photos'), findsOneWidget);
    await t.sendKeyDownEvent(Platform.isMacOS
        ? LogicalKeyboardKey.metaLeft
        : LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.comma);
    await t.sendKeyUpEvent(Platform.isMacOS
        ? LogicalKeyboardKey.metaLeft
        : LogicalKeyboardKey.controlLeft);
    await wait(t, 500);
    if (key('settings-photos').evaluate().isEmpty) {
      // A Mac's own menu bar is not part of the test window.
      await settings.setFlag('photosOff');
      await start(t, app('first, off'));
      expect(key('start-photos'), findsNothing);
      await settings.clearFlag('photosOff');
      await start(t, app('first, on'));
    } else {
      await t.ensureVisible(key('settings-photos'));
      await wait(t, 300);
      await shot(t, '01 the setting');
      await tap(t, key('settings-photos'));
      expect(await settings.flag('photosOff'), isTrue);
      await tap(t, key('settings-photos'));
      expect(await settings.flag('photosOff'), isFalse);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await wait(t, 400);
    }
    await shot(t, '02 start page');
    // It asks for the folder at once.
    await tap(t, key('start-photos'));
    await until(t, () => gridFilled(t), 'the small pictures');
    var s = session(t);
    expect(s.photos, hasLength(12 + samples));
    await shot(t, '04 all photos');

    Photo named(String title) => s.photos.singleWhere((f) => f.title == title);
    PhotoMarks marks(String title) => s.marksOf(named(title));
    Finder tile(String title) => key('photo ${named(title).id}');

    // A small window (the Mac build machine) shows fewer rows: scroll first.
    Future<void> tapTile(WidgetTester t, String title) async {
      final grid = find.descendant(
          of: find.byType(PhotoGrid), matching: find.byType(Scrollable));
      if (tile(title).evaluate().isEmpty) {
        t.state<ScrollableState>(grid.first).position.jumpTo(0);
        await wait(t, 100);
        await t.scrollUntilVisible(tile(title), 100, scrollable: grid.first);
      }
      await t.ensureVisible(tile(title));
      await wait(t, 200);
      await tap(t, tile(title));
    }

    // Marks with the keyboard, one and many at once.
    await tapTile(t, 'DSC_0001');
    await press(t, LogicalKeyboardKey.digit5);
    expect(marks('DSC_0001').stars, 5);
    await press(t, LogicalKeyboardKey.arrowRight);
    await press(t, LogicalKeyboardKey.digit3);
    expect(marks('DSC_0002').stars, 3);
    await press(t, LogicalKeyboardKey.arrowRight);
    await press(t, LogicalKeyboardKey.keyX);
    expect(marks('DSC_0003').rejected, isTrue);
    await press(t, LogicalKeyboardKey.keyU);
    expect(marks('DSC_0003').rejected, isFalse);
    await press(t, LogicalKeyboardKey.keyX);
    await tapTile(t, 'DSC_0001');
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tapTile(t, 'DSC_0004');
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(s.selected, hasLength(4));
    await tap(t, key('mark-color-green'));
    expect(marks('DSC_0004').color, PhotoColor.green);
    await tap(t, key('mark-labels'));
    await tap(t, key('mark-label-Facebook'));
    await shot(t, '05 labels for four photos');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await wait(t, 300);
    await tap(t, key('mark-albums'));
    await tap(t, key('mark-new-album'));
    await t.enterText(find.byType(TextField), 'Best of 2026');
    await tap(t, find.widgetWithText(FilledButton, 'Add'));
    expect(marks('DSC_0002').albums, hasLength(1));
    await tap(t, key('mark-keywords'));
    await t.enterText(key('keyword-text'), 'garden, лето');
    await tap(t, find.text('Done'));
    expect(marks('DSC_0004').keywords, {'garden', 'лето'});
    await shot(t, '06 marked');

    // Undo and redo.
    await tap(t, key('photos-undo'));
    expect(marks('DSC_0004').keywords, isEmpty);
    await tap(t, key('photos-redo'));
    expect(marks('DSC_0004').keywords, hasLength(2));

    // Filters.
    await tap(t, key('filter-star-3'));
    expect([for (final f in s.visible) f.title], ['DSC_0001', 'DSC_0002']);
    await shot(t, '07 three stars or more');
    await tap(t, key('filter-clear'));
    await tap(t, key('album Best of 2026'));
    expect(s.visible, hasLength(4));
    await tap(t, key('filter-clear'));
    await tap(t, key('filter-files-rawOnly'));
    expect(s.visible.length, greaterThanOrEqualTo(2));
    await tap(t, key('filter-clear'));

    // One large picture, RAW and JPEG, the pick.
    await tapTile(t, 'DSC_0001');
    await press(t, LogicalKeyboardKey.enter);
    await shot(t, '08 one photo');
    await press(t, LogicalKeyboardKey.arrowRight);
    expect(s.current!.title, 'DSC_0002');
    await tap(t, key('photos-pair'));
    await tap(t, key('photos-zoom'));
    await t.dragFrom(t.getCenter(find.byType(PhotoPane).first),
        const Offset(120, 60), kind: PointerDeviceKind.mouse);
    final zooms = {
      for (final e in find.byType(PhotoPane).evaluate())
        (e.widget as PhotoPane).zoom,
    };
    expect(zooms, hasLength(1), reason: 'both move together');
    expect(zooms.single.scale, greaterThan(1));
    await tap(t, key('pick-raw'));
    expect(marks('DSC_0002').editPick, PhotoKind.raw);
    await shot(t, '09 RAW and JPEG side by side');
    await press(t, LogicalKeyboardKey.keyZ);
    await tap(t, key('photos-pair'));
    for (final (title, name) in [
      ('P_01 turned', '10 turned the right way up'),
      ('P_02 small inside', '11 only a small picture inside'),
      ('P_03 none inside', '12 no picture inside'),
      ('P_04 empty', '13 empty file'),
      ('P_05 cut off', '14 cut off'),
      ('P_06 text', '15 not a photo'),
    ]) {
      s.showOne(named(title));
      await shot(t, name);
      expect(key('photo-problem'),
          title == 'P_01 turned' ? findsNothing : findsOneWidget,
          reason: title);
    }

    // Two photos side by side.
    await press(t, LogicalKeyboardKey.escape);
    await tapTile(t, 'DSC_0001');
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tapTile(t, 'DSC_0004');
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await press(t, LogicalKeyboardKey.keyC);
    expect((s.left!.title, s.right!.title), ('DSC_0001', 'DSC_0004'));
    await tap(t, key('compare-right'));
    await press(t, LogicalKeyboardKey.digit2);
    expect((marks('DSC_0001').stars, marks('DSC_0004').stars), (5, 2));
    await shot(t, '16 compare');
    await press(t, LogicalKeyboardKey.escape);

    // The same with real photos, for people who look at the screenshots.
    if (samples > 0) {
      s.showOne(named('Z_f_6886'));
      await shot(t, '21 a real photo');
      s.togglePair();
      await tap(t, key('photos-zoom'));
      await shot(t, '22 real RAW and JPEG, zoomed in');
      await tap(t, key('photos-zoom'));
      s.togglePair();
      s.showOne(named('E5700_4456'));
      await press(t, LogicalKeyboardKey.keyR);
      await shot(t, '23 an old camera, small picture inside');
      await press(t, LogicalKeyboardKey.keyR);
      s.showGrid();
      s.click(named('D850_1841'));
      s.click(named('D5600_1415'), toggle: true);
      s.compare();
      await shot(t, '24 two real photos');
      s.showGrid();
      s.click(named('DSC_0004'));
      await wait(t, 200);
    }

    // The Recycle Bin: No moves nothing, Yes exactly the listed files.
    expect(sealOf(shoot), seal);
    await tap(t, key('photos-move-rejects'));
    await shot(t, '17 the question');
    await tap(t, key('reject-no'));
    expect(sealOf(shoot), seal);
    expect(bin.asked, isEmpty);
    await tap(t, key('photos-move-rejects'));
    await tap(t, key('reject-rawOnly'));
    await tap(t, key('reject-yes'));
    await until(t, () => !s.scanning && bin.asked.isNotEmpty, 'the move');
    expect(bin.asked.map(p.basename), ['DSC_0003.NEF']);
    seal = {...seal}..remove('DSC_0003.NEF');
    expect(sealOf(shoot), seal);
    expect(marks('DSC_0003').rejected, isTrue);
    await shot(t, '18 after the move');

    // Closed and opened again: the folder and all marks are back.
    await tap(t, key('photos-back'));
    await start(t, const SizedBox());
    await start(t, app('second'));
    await tap(t, key('start-photos-last'));
    await until(t, () => find.byType(PhotosScreen).evaluate().isNotEmpty &&
        screen(t).session != null && gridFilled(t), 'the folder of last time');
    s = session(t);
    expect(marks('DSC_0001'), isNot(PhotoMarks.none));
    expect((marks('DSC_0001').stars, marks('DSC_0004').stars), (5, 2));
    expect(marks('DSC_0002').editPick, PhotoKind.raw);
    expect(s.marker.canUndo, isTrue);

    // The folder goes away and turns up under another name.
    final moved = p.join(tmp.path, 'Best of the wedding');
    await s.allDone;
    await wait(t, 600);
    Directory(shoot).renameSync(moved);
    await s.reload();
    await shot(t, '19 the folder is gone');
    expect(s.folderProblem, isNotNull);
    folders.next = moved;
    await tap(t, find.text('Show me where it is now'));
    await until(t, () => s.photos.isNotEmpty && gridFilled(t), 'the new place');
    await wait(t, 500);
    expect((marks('DSC_0001').stars, marks('DSC_0004').stars), (5, 2));
    await shot(t, '20 found again');
    await tap(t, key('photos-subfolders'));
    await until(t, () => !s.scanning && gridFilled(t), 'the subfolder');
    expect(s.photos.where((f) => f.title == 'DSC_0001'), hasLength(2));
    expect(sealOf(moved), seal, reason: 'the originals');
    await tap(t, key('photos-back'));
    await until(t, () => find.byType(PhotosScreen).evaluate().isEmpty,
        'the start page', seconds: 5);
    await start(t, const SizedBox());
  }, timeout: const Timeout(Duration(minutes: 6)));

  testWidgets('editing', (t) async {
    final shoot = p.join(tmp.path, 'Garden');
    putPairs(shoot, 4);
    put(shoot, 'P_01 turned.JPG', jpegPhoto('turned', orientation: 6));
    put(shoot, 'P_02 only RAW.NEF', nefPhoto('raw'));
    final samples = putSamples(shoot);
    final seal = sealOf(shoot);
    final settings = prefs();
    final folders = NextFolder()..next = shoot;
    Widget app(String run) => photosApp(
        key: ValueKey(run), root: tmp.path, prefs: settings,
        bin: FolderBin(p.join(tmp.path, 'bin')), folders: folders);
    await start(t, app('first'));
    await tap(t, key('start-photos'));
    await until(t, () => gridFilled(t), 'the small pictures');
    var s = session(t);
    Photo named(String title) => s.photos.singleWhere((f) => f.title == title);
    PhotoEdit edit(String title) => s.marksOf(named(title)).edit;

    /// The edit view shows its photo as it is edited now.
    bool sharp() {
      final photo = s.current!;
      final e = find.byType(PhotoPane).evaluate();
      return s.draft.value == null &&
          e.isNotEmpty &&
          !(e.first.widget as PhotoPane).live &&
          (e.first.widget as PhotoPane).edit == s.marksOf(photo).edit &&
          drawnIn(t, photo.jpeg!) == s.marksOf(photo).edit;
    }

    Future<void> pull(PhotoAdjust a, double part) async {
      final slider = find.descendant(
          of: key('adjust-${a.name}'), matching: find.byType(Slider));
      await t.ensureVisible(slider);
      await wait(t, 100);
      final box = t.getRect(slider);
      final hand = await t.startGesture(box.center, kind: PointerDeviceKind.mouse);
      for (var i = 1; i <= 8; i++) {
        await hand.moveTo(box.center + Offset(box.width / 2 * part * i / 8, 0));
        await wait(t, 30);
      }
      await hand.up();
      await until(t, sharp, '${a.name} on the screen');
    }

    // The owner's usual three, on a real photo when there is one.
    final first = samples > 0 ? 'Z_f_6886' : 'DSC_0001';
    s.click(named(first));
    await wait(t, 200);
    await press(t, LogicalKeyboardKey.keyE);
    expect(s.view, PhotoView.edit);
    await until(t, sharp, 'the photo to edit');
    await shot(t, '31 the edit view');
    final undoBefore = s.marker.undoName;
    await pull(PhotoAdjust.shadows, .45);
    await pull(PhotoAdjust.saturation, .15);
    await pull(PhotoAdjust.clarity, .35);
    final e = edit(first);
    expect(e.value(PhotoAdjust.shadows), inInclusiveRange(30, 60));
    expect(e.value(PhotoAdjust.saturation), inInclusiveRange(5, 25));
    expect(e.value(PhotoAdjust.clarity), inInclusiveRange(20, 50));
    expect(s.marker.undoName, startsWith('Clarity +'));
    await shot(t, '32 shadows, saturation and clarity');
    await press(t, LogicalKeyboardKey.keyB);
    await shot(t, '33 before');
    await press(t, LogicalKeyboardKey.keyB);

    // One drag is one undo step.
    for (var i = 0; i < 3; i++) {
      await tap(t, key('photos-undo'));
    }
    expect(edit(first), PhotoEdit.none);
    expect(s.marker.undoName, undoBefore);
    for (var i = 0; i < 3; i++) {
      await tap(t, key('photos-redo'));
    }
    expect(edit(first), e);

    // Typing a number: the digits are no stars.
    await t.ensureVisible(key('section-photo.Light'));
    await tap(t, key('section-photo.Light'));
    final number = find.descendant(
        of: key('adjust-highlights'), matching: find.byType(TextField));
    await t.ensureVisible(number);
    await tap(t, number);
    await t.enterText(number, '-19');
    await t.sendKeyEvent(LogicalKeyboardKey.digit5);
    await t.testTextInput.receiveAction(TextInputAction.done);
    await wait(t, 300);
    expect(edit(first).value(PhotoAdjust.highlights), -19);
    expect(s.marksOf(named(first)).stars, 0);

    // Zoomed in: the piece on the screen is drawn from every pixel.
    await until(t, sharp, 'the photo again');
    await tap(t, key('photos-zoom'));
    await wait(t, 2500);
    await shot(t, '34 zoomed in');
    await tap(t, key('photos-zoom'));

    // Crop and straighten.
    await press(t, LogicalKeyboardKey.keyR);
    await until(t, () => key('photo-crop').evaluate().isNotEmpty &&
        key('crop-size').evaluate().isNotEmpty, 'the crop tool');
    await wait(t, 700);
    await shot(t, '35 crop');
    await tap(t, key('shape-1:1'));
    var c = edit(first);
    final (w, h) = c.sizeOf((await s.frameOf(named(first).jpeg!))!);
    expect(w / h, closeTo(1, .002));
    await t.dragFrom(t.getCenter(key('photo-crop')), const Offset(-60, 0),
        kind: PointerDeviceKind.mouse);
    await wait(t, 300);
    expect(edit(first).crop!.centerX, lessThan(c.crop!.centerX));
    final angle = find.descendant(
        of: key('crop-angle'), matching: find.byType(Slider));
    final at = t.getRect(angle);
    final hand = await t.startGesture(at.center, kind: PointerDeviceKind.mouse);
    await hand.moveBy(Offset(at.width * .1, 0));
    await wait(t, 200);
    await hand.moveBy(Offset(at.width * .05, 0));
    await shot(t, '36 straighten');
    await hand.up();
    await wait(t, 300);
    c = edit(first);
    expect(c.angle, greaterThan(1));
    expect(s.marker.undoName, 'Straighten');
    await press(t, LogicalKeyboardKey.keyR);
    await until(t, sharp, 'the cropped photo');
    await shot(t, '37 cropped');

    // The same edits on many, without and with the crop.
    Future<void> ctrl(LogicalKeyboardKey k) async {
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await press(t, k);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await wait(t, 300);
    }

    await ctrl(LogicalKeyboardKey.keyC);
    expect(s.copied, c);
    await press(t, LogicalKeyboardKey.escape);
    expect(s.view, PhotoView.grid);
    await ctrl(LogicalKeyboardKey.keyA);
    final own = s.selected.length;
    await ctrl(LogicalKeyboardKey.keyV);
    await until(t, () => edit('DSC_0002').hasLight, 'the pasted edits');
    expect(edit('DSC_0002').hasFrame, isFalse);
    expect(edit(first).crop, c.crop, reason: 'keeps its own crop');
    expect(edit('P_02 only RAW').hasLight, isTrue);
    expect(own, s.photos.length);
    await until(t, () => gridFilled(t), 'the small pictures as edited');
    await wait(t, 1500);
    await shot(t, '38 pasted on all');
    await tap(t, key('photos-undo'));
    expect(edit('DSC_0002').isNone, isTrue);
    await tap(t, key('photos-redo'));

    // A photo taken upright, and one that is only RAW.
    s.showEdit(named('P_01 turned'));
    await until(t, sharp, 'the upright photo');
    await shot(t, '39 an upright photo');
    s.showEdit(named('P_02 only RAW'));
    await until(t, () => key('edit-not-possible').evaluate().isNotEmpty, 'why not');
    await shot(t, '40 only RAW');

    // New JPEGs in both sizes.
    final to = p.join(tmp.path, 'for Facebook');
    Directory(to).createSync();
    s.showGrid();
    await ctrl(LogicalKeyboardKey.keyA);
    folders.next = shoot;
    await tap(t, key('mark-more'));
    await shot(t, '41 the menu More');
    await tap(t, key('mark-more'));
    await tap(t, key('mark-save'));
    await shot(t, '42 save');
    await tap(t, key('save-social'));
    await tap(t, key('save-choose'));
    expect(key('save-among'), findsOneWidget);
    await shot(t, '43 among the originals');
    folders.next = to;
    await tap(t, key('save-among-no'));
    await until(t, () => key('save-result').evaluate().isNotEmpty,
        'all photos saved', seconds: 120);
    await shot(t, '44 saved');
    await tap(t, key('save-ok'));
    final files = [
      for (final f in Directory(to).listSync()) p.basename(f.path),
    ];
    // (all but the drawn RAW, which has nothing from a sensor in it)
    expect(files, hasLength(s.photos.length - 1));
    expect(files, contains('$first-social.jpg'));
    s.showEdit(named(first));
    await until(t, sharp, 'the first again');
    final watch = Stopwatch()..start();
    await tap(t, key('edit-save'));
    await tap(t, key('save-full'));
    await tap(t, key('save-choose'));
    await until(t, () => key('save-result').evaluate().isNotEmpty,
        'one in full size', seconds: 120);
    time('save one photo in full size: ${watch.elapsedMilliseconds} ms '
        '(with the clicks)');
    await tap(t, key('save-ok'));
    final full = readPhotoInfo(p.join(to, '$first-edited.jpg'), PhotoKind.jpeg);
    expect(full.width, full.height);
    if (samples > 0) expect(full.width, greaterThan(1500));

    // Closed and opened again: the edits are back. The originals are as
    // they were, and nothing is next to them.
    expect(sealOf(shoot), seal, reason: 'the originals');
    await press(t, LogicalKeyboardKey.escape);
    await tap(t, key('photos-back'));
    await start(t, const SizedBox());
    await start(t, app('second'));
    await tap(t, key('start-photos-last'));
    await until(t, () => find.byType(PhotosScreen).evaluate().isNotEmpty &&
        screen(t).session != null && gridFilled(t), 'the folder of last time');
    s = session(t);
    expect(edit(first), c);
    expect(edit('DSC_0002').hasLight, isTrue);
    expect(s.marker.canUndo, isTrue);

    // How fast a slider follows, on the largest photo there is.
    s.showEdit(named(samples > 0 ? 'D850_1841' : first));
    final opening = Stopwatch()..start();
    await until(t, sharp, 'the largest photo');
    time('open the largest photo for editing: ${opening.elapsedMilliseconds} ms');
    final slider = find.descendant(
        of: key('adjust-shadows'), matching: find.byType(Slider));
    await t.ensureVisible(slider);
    await wait(t, 200);
    final box = t.getRect(slider);
    final drag = await t.startGesture(box.center, kind: PointerDeviceKind.mouse);
    final steps = <int>[];
    for (var i = 1; i <= 25; i++) {
      await drag.moveTo(box.center + Offset(i * 3.0, 0));
      final step = Stopwatch()..start();
      await t.pump();
      await until(
          t, () => drawnIn(t, s.current!.jpeg!) == s.draft.value, 'step $i');
      steps.add(step.elapsedMilliseconds);
    }
    final let = Stopwatch()..start();
    await drag.up();
    await until(t, sharp, 'the sharp photo');
    steps.sort();
    time('a slider step: ${steps[12]} ms, slowest ${steps.last} ms; sharp '
        '${let.elapsedMilliseconds} ms after letting go');
    await press(t, LogicalKeyboardKey.escape);
    await tap(t, key('photos-back'));
    await start(t, const SizedBox());
  }, timeout: const Timeout(Duration(minutes: 8)));

  testWidgets('editing a RAW', (t) async {
    final samples = photoSamples();
    if (samples.isEmpty) return;
    final shoot = p.join(tmp.path, 'Raw');
    for (final (title, sample) in [
      ('1 street', 'D850'), ('2 lake', 'Z_8_'), ('3 dog', 'D5600'), //
      ('4 new form', 'Z_f'),
    ]) {
      final raw = samples.singleWhere((f) => p.basename(f.path).startsWith(sample));
      put(shoot, '$title.NEF', raw.readAsBytesSync());
      put(shoot, '$title.JPG', jpegOfSample(raw)!);
    }
    final seal = sealOf(shoot);
    final folders = NextFolder()..next = shoot;
    await start(t, photosApp(
        key: const ValueKey('raw'), root: tmp.path, prefs: prefs(),
        bin: FolderBin(p.join(tmp.path, 'bin')), folders: folders));
    await tap(t, key('start-photos'));
    await until(t, () => gridFilled(t), 'the small pictures');
    final s = session(t);
    PhotoEdit edit() => s.marksOf(s.current!).edit;
    bool sharp() =>
        s.draft.value == null && drawnIn(t, s.current!.raw!) == edit();
    await press(t, LogicalKeyboardKey.keyE);
    for (final (i, name) in ['street', 'lake', 'dog'].indexed) {
      if (i > 0) await press(t, LogicalKeyboardKey.arrowRight);
      await t.tap(find.text('Edit RAW'));
      final watch = Stopwatch()..start();
      await until(t, sharp, 'the RAW');
      time('open the RAW of the $name: ${watch.elapsedMilliseconds} ms');
      await shot(t, '50-raw-$name');
      await s.edit([s.current!], 'Shadows', (e) => e
          .withValue(PhotoAdjust.shadows, 70)
          .withValue(PhotoAdjust.highlights, -60));
      watch.reset();
      await until(t, sharp, 'the edited RAW');
      time('edit it: ${watch.elapsedMilliseconds} ms');
      await shot(t, '51-raw-$name-edited');
      watch.reset();
      final jpeg = await s.engine.jpeg(s.current!.raw!, edit(), side: 0, quality: 92);
      time('save it in full: ${watch.elapsedMilliseconds} ms, ${jpeg.length ~/ 1000} KB');
      File(p.join(out.path, 'raw $name.jpg')).writeAsBytesSync(jpeg);
    }
    await press(t, LogicalKeyboardKey.arrowRight);
    await t.tap(find.text('Edit RAW'));
    await until(t, () => key('edit-not-possible').evaluate().isNotEmpty, 'why not');
    await wait(t, 500);
    await shot(t, '52-raw-new-form');
    await press(t, LogicalKeyboardKey.escape);
    await until(t, () => gridFilled(t), 'the small pictures as edited');
    await wait(t, 1500);
    await shot(t, '53-raw-grid');
    expect(sealOf(shoot), seal);
    expect(t.takeException(), isNull);
  }, timeout: const Timeout(Duration(minutes: 5)));

  testWidgets('files change while the folder is open', (t) async {
    final shoot = p.join(tmp.path, 'Harbour');
    putPairs(shoot, 40);
    final to = p.join(tmp.path, 'new');
    Directory(to).createSync();
    final folders = NextFolder()..next = shoot;
    await start(t, photosApp(
        key: const ValueKey('changes'), root: tmp.path, prefs: prefs(),
        bin: FolderBin(p.join(tmp.path, 'bin')), folders: folders));
    await tap(t, key('start-photos'));
    await until(t, () => gridFilled(t), 'the small pictures');
    final s = session(t);
    await s.allDone;

    // Swapped for another photo under the same name.
    await press(t, LogicalKeyboardKey.digit5);
    await press(t, LogicalKeyboardKey.enter);
    final old = s.current!;
    put(shoot, 'DSC_0001.JPG', jpegPhoto('another one, longer', picture: drawnSmall));
    await until(t, () => !identical(s.current, old), 'the new photo', seconds: 10);
    await wait(t, 500);
    expect(s.marksOf(s.current!).stars, 5, reason: 'its RAW is still the same photo');
    await shot(t, '80-changed');

    // The RAW was edited, and is gone.
    await press(t, LogicalKeyboardKey.arrowRight);
    await s.mark([s.current!], 'RAW', (m) => m.withEditPick(PhotoKind.raw));
    await s.edit([s.current!], 'Shadows', (e) => e.withValue(PhotoAdjust.shadows, 60));
    File(p.join(shoot, 'DSC_0002.NEF')).deleteSync();
    await until(t, () => key('edits-left').evaluate().isNotEmpty, 'the note', seconds: 10);
    await wait(t, 500);
    await shot(t, '81-edits-left');
    await press(t, LogicalKeyboardKey.keyE);
    await wait(t, 500);
    await shot(t, '82-edits-left-panel');

    // Deleted.
    await press(t, LogicalKeyboardKey.escape);
    for (final e in ['JPG', 'NEF']) {
      File(p.join(shoot, 'DSC_0003.$e')).deleteSync();
    }
    await until(t, () => s.photos.length == 39, 'the look', seconds: 10);
    await until(t, () => find.text('DSC_0003 is not in the folder any more.')
        .evaluate().isNotEmpty, 'the message', seconds: 5);
    await wait(t, 400);
    await shot(t, '83-gone');

    // The folder can still be renamed from outside: nothing holds it.
    Directory(shoot).renameSync('$shoot 2');
    await until(t, () => s.folderProblem != null, 'the note', seconds: 10);
    Directory('$shoot 2').renameSync(shoot);
    await until(t, () => s.photos.length == 39, 'the photos', seconds: 10);
    await until(t, () => gridFilled(t), 'the small pictures');

    // Closing while it saves, and stopping.
    folders.next = to;
    s.selectAll();
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await press(t, LogicalKeyboardKey.keyS);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tap(t, key('save-full'));
    await t.tap(key('save-choose'));
    await until(t, () => key('save-running').evaluate().isNotEmpty, 'saving');
    final answer = t.binding.handleRequestAppExit();
    await shot(t, '84-close-while-saving');
    await t.tap(key('save-close-no'));
    await t.pump();
    expect(await answer, ui.AppExitResponse.cancel);
    final watch = Stopwatch()..start();
    await t.tap(key('save-stop'));
    await until(t, () => key('save-result').evaluate().isNotEmpty, 'the end');
    time('stop saving: ${watch.elapsedMilliseconds} ms');
    expect(watch.elapsedMilliseconds, lessThan(3000));
    await shot(t, '85-stopped');
    await tap(t, key('save-ok'));
    expect(Directory(to).listSync().where((f) => !f.path.endsWith('.jpg')), isEmpty);
    expect(t.takeException(), isNull);
  }, timeout: const Timeout(Duration(minutes: 4)));

  // Nothing of the Photos page: only the video editor and its player.
  testWidgets('an empty video opens in the editor', (t) async {
    final store = ProjectStore.atPath(p.join(tmp.path, 'projects'));
    await store.create('Empty');
    await start(t, photosApp(
        key: const ValueKey('empty'), root: tmp.path, prefs: prefs(),
        bin: FolderBin(p.join(tmp.path, 'bin'))));
    await until(t, () => find.text('Empty').evaluate().isNotEmpty, 'the video in the list');
    await tap(t, find.text('Empty'));
    await until(t, () => find.byType(EditorScreen).evaluate().isNotEmpty, 'the editor');
    await wait(t, 8000);
    time('An empty video in the editor: open for 8 seconds');
    expect(t.takeException(), isNull);
  }, tags: 'player', timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('photos into a video, and the look of one on a clip', (t) async {
    final shoot = p.join(tmp.path, 'Trip');
    putPairs(shoot, 2);
    final samples = photoSamples();
    var putCount = 0;
    for (final f in samples.where((f) => RegExp('D5600|Z_8_|Z_6_').hasMatch(f.path))) {
      put(shoot, p.basename(f.path), f.readAsBytesSync());
      putCount++;
    }
    final seal = sealOf(shoot);
    final folders = NextFolder()..next = shoot;
    await start(t, photosApp(
        key: const ValueKey('video'), root: tmp.path, prefs: prefs(),
        bin: FolderBin(p.join(tmp.path, 'bin')), folders: folders));
    await tap(t, key('start-photos'));
    await until(t, () => gridFilled(t), 'the small pictures');
    final s = session(t);
    await s.edit([s.photos.first], 'Light', (e) => e
        .withValue(PhotoAdjust.temperature, 50)
        .withValue(PhotoAdjust.saturation, 40));
    expect(await s.copyEdits(), isTrue);
    s.selectAll();
    await wait(t, 300);
    await tap(t, key('mark-more'));
    await tap(t, key('edits-video'));
    await until(t, () => key('video-question').evaluate().isNotEmpty, 'the question');
    await shot(t, '60-into-a-video');
    time('Photos into a video: asked');
    await tap(t, key('video-go'));
    await until(t, () => find.byType(EditorScreen).evaluate().isNotEmpty, 'the editor', seconds: 90);
    time('Photos into a video: the editor is open');
    // On the timeline, and saved. The project file is only read once the
    // app has written it: Windows does not let a file be replaced while it
    // is open somewhere else.
    bool saved() =>
        find.text('DSC_0002-video.jpg').evaluate().isNotEmpty &&
        PerfLog.instance.last(kPerfLogLines).any((l) => l.contains(' save end'));
    Future<List<Clip>> clips() async {
      final store = ProjectStore.atPath(p.join(tmp.path, 'projects'));
      return (await store.load((await store.list()).single.id)).clips;
    }
    var told = 0;
    for (var i = 0; !saved(); i++) {
      // What the app is doing, should it take long or end.
      for (final line in PerfLog.instance.last(kPerfLogLines).skip(told)) {
        told++;
        debugPrint('LOG: $line');
      }
      if (i > 60) {
        debugPrint('SCREEN: ${[
          for (final e in find.byType(Text).evaluate()) (e.widget as Text).data,
        ].nonNulls.join(' | ')}');
        fail('the photos are not in the video');
      }
      await wait(t, 500);
    }
    await wait(t, 1500);
    expect(await clips(), hasLength(2 + putCount));
    expect((await clips()).every((c) => c.type == ClipType.photo), isTrue);
    await shot(t, '61-photos-in-the-video');
    time('Photos into a video: on the timeline');
    await tap(t, find.text('DSC_0002-video.jpg'));
    await shot(t, '62-a-photo-clip');
    expect(copiedLook.value, isNotNull);

    // Edit in Photos: the original opens, the video gets the new copy, and
    // the playhead stays. Undo puts the old copy back.
    Clip second(List<Clip> all) =>
        all.singleWhere((c) => p.basename(c.path).startsWith('DSC_0002'));
    final before = second(await clips()).path;
    final dir = Directory(p.dirname(before));
    final copies = dir.listSync().length;
    await tap(t, key('edit-in-photos'));
    await until(t, () => find.byType(PhotosScreen).evaluate().isNotEmpty &&
        screen(t).session?.current != null, 'the photo on the Photos page');
    await wait(t, 1500);
    final page = session(t);
    expect(page.current!.title, 'DSC_0002');
    await page.edit([page.current!], 'Light', (e) => e
        .withValue(PhotoAdjust.exposure, -60));
    await wait(t, 1500);
    await shot(t, '63-edit-in-photos');
    await tap(t, key('photos-to-video'));
    await until(t, () => find.byType(PhotosScreen).evaluate().isEmpty,
        'the video again', seconds: 60);
    await wait(t, 3000);
    final after = second(await clips()).path;
    expect(after, isNot(before));
    expect(p.dirname(after), dir.path);
    expect(File(after).existsSync(), isTrue);
    expect(File(before).existsSync(), isTrue);
    expect(dir.listSync().length, copies + 1);
    await shot(t, '64-the-new-copy-in-the-video');
    time('Edit in Photos: there and back');
    await tap(t, find.byIcon(Icons.undo));
    await wait(t, 2500);
    expect(second(await clips()).path, before);
    expect(sealOf(shoot), seal);
    expect(t.takeException(), isNull);
  }, tags: 'video', timeout: const Timeout(Duration(minutes: 5)));

  testWidgets('HDR', (t) async {
    final samples = photoSamples();
    if (samples.isEmpty) return;
    final shoot = p.join(tmp.path, 'Lake');
    // One RAW drawn darker and brighter stands for three photos.
    final raw = samples.singleWhere((f) => p.basename(f.path).startsWith('Z_8_'));
    final nef = PhotoFile(path: raw.path, kind: PhotoKind.raw, size: 1, modifiedMs: 1);
    final engine = PhotoEngine();
    for (final (i, stops) in [0.0, -2.0, 2.0].indexed) {
      put(shoot, 'BKT_${i + 1}.JPG', await engine.jpeg(nef,
          PhotoEdit.none.withValue(PhotoAdjust.exposure, stops), side: 0, quality: 95));
    }
    await engine.close();
    final seal = sealOf(shoot);
    final folders = NextFolder()..next = shoot;
    await start(t, photosApp(
        key: const ValueKey('hdr app'), root: tmp.path, prefs: prefs(),
        bin: FolderBin(p.join(tmp.path, 'bin')), folders: folders));
    await tap(t, key('start-photos'));
    await until(t, () => gridFilled(t), 'the small pictures');
    session(t).selectAll();
    await wait(t, 300);
    await tap(t, key('mark-more'));
    final watch = Stopwatch()..start();
    await tap(t, key('edits-hdr'));
    await until(t, () => key('hdr-picture').evaluate().isNotEmpty, 'the HDR photo', seconds: 90);
    time('HDR from three JPEGs of 45 megapixels: ${watch.elapsedMilliseconds} ms');
    await wait(t, 1500);
    await shot(t, '70-hdr');
    folders.next = (Directory(p.join(tmp.path, 'out'))..createSync()).path;
    await tap(t, key('hdr-save'));
    await tap(t, key('save-full'));
    watch.reset();
    await tap(t, key('save-choose'));
    await until(t, () => key('save-result').evaluate().isNotEmpty, 'the new file', seconds: 120);
    time('save it in full: ${watch.elapsedMilliseconds} ms');
    await tap(t, key('save-ok'));
    final made = File(p.join(folders.next!, 'BKT_1-HDR.jpg'));
    expect(made.existsSync(), isTrue);
    made.copySync(p.join(out.path, 'hdr.jpg'));
    expect(sealOf(shoot), seal);
    expect(t.takeException(), isNull);
  }, timeout: const Timeout(Duration(minutes: 5)));

  testWidgets('people', (t) async {
    // The file that tells faces apart (tool/photos/get_face_model.py).
    final model = env('CLIPFORGE_FACE_MODEL', '');
    if (model.isEmpty) return;
    final shoot = p.join(tmp.path, 'Party');
    final src = env('CLIPFORGE_SRC', '.');
    for (final (i, name) in const [
      'drawn_face', 'drawn_face_2', 'drawn_face', 'drawn_big', 'drawn_face_2', //
    ].indexed) {
      put(shoot, 'P_${i + 1}.JPG', jpegPhoto('party $i',
          picture: File('$src/test/photos/fixtures/$name.jpg').readAsBytesSync()));
    }
    final seal = sealOf(shoot);
    final documents = _ChosenFile(put(tmp.path, 'wrong.onnx', [1, 2, 3]).path);
    await start(t, photosApp(
        key: const ValueKey('people app'), root: tmp.path, prefs: prefs(),
        bin: FolderBin(p.join(tmp.path, 'bin')),
        folders: NextFolder()..next = shoot, documents: documents));
    await tap(t, key('start-photos'));
    await until(t, () => gridFilled(t), 'the small pictures');
    await tap(t, key('photos-people'));
    await until(t, () => key('people-model').evaluate().isNotEmpty, 'the question for the file');
    await tap(t, key('people-model'));
    await until(t, () => key('people-problem').evaluate().isNotEmpty, 'the wrong file');
    await shot(t, '80-people-file');
    documents.path = model;
    await tap(t, key('people-model'));
    final s = session(t);
    await until(t, () => !s.people.searching && s.people.left.isEmpty, 'all faces', seconds: 90);
    expect(s.people.failed, 0);
    expect(s.people.groups.expand((g) => g), hasLength(4));
    await wait(t, 1200);
    await shot(t, '81-people-faces');
    await tap(t, key('people-name-0'));
    await t.enterText(key('people-who-text'), 'Anna');
    await shot(t, '82-people-who');
    await tap(t, key('people-who-save'));
    await until(t, () => key('people-yes').evaluate().isNotEmpty, 'the question');
    await wait(t, 800);
    await shot(t, '83-people-offer');
    await tap(t, key('people-yes'));
    await until(t, () => key('people-yes').evaluate().isEmpty, 'the names');
    expect(s.marker.people.single.name, 'Anna');
    await tap(t, key('people-close'));
    await shot(t, '84-people-list');
    await tap(t, key('photos-back'));
    expect(sealOf(shoot), seal);
    expect(t.takeException(), isNull);
  }, timeout: const Timeout(Duration(minutes: 4)));

  testWidgets('parts and spots', (t) async {
    // The camera's own JPEGs out of the samples; without samples a drawing.
    final shoot = p.join(tmp.path, 'Field');
    final samples = photoSamples();
    void photo(String title, String sample) {
      final raw = samples
          .where((f) => p.basename(f.path).startsWith(sample))
          .firstOrNull;
      put(shoot, '$title.JPG',
          raw == null ? jpegPhoto(title) : jpegOfSample(raw)!);
    }

    photo('1 field', 'Z_7_2');
    photo('2 table', 'Z_6_3');
    photo('3 road', 'D3100');
    photo('4 dog', 'D70_');
    photo('5 mountain', 'E5700');
    final seal = sealOf(shoot);
    final folders = NextFolder()..next = shoot;
    await start(t, photosApp(
        key: const ValueKey('parts'), root: tmp.path, prefs: prefs(),
        bin: FolderBin(p.join(tmp.path, 'bin')), folders: folders));
    await tap(t, key('start-photos'));
    await until(t, () => gridFilled(t), 'the small pictures');
    final s = session(t);
    PhotoEdit edit() => s.marksOf(s.current!).edit;
    bool sharp() =>
        s.draft.value == null && drawnIn(t, s.current!.jpeg!) == edit();
    Future<void> drag(List<(double, double)> way) async {
      final box = t.getRect(key('photo-local'));
      Offset at((double, double) p) =>
          box.topLeft + Offset(box.width * p.$1, box.height * p.$2);
      final hand = await t.startGesture(at(way.first), kind: PointerDeviceKind.mouse);
      for (var i = 1; i < way.length; i++) {
        for (var k = 1; k <= 12; k++) {
          await hand.moveTo(Offset.lerp(at(way[i - 1]), at(way[i]), k / 12)!);
          await wait(t, 8);
        }
      }
      await hand.up();
      await wait(t, 100);
    }

    Future<void> see(String k) async {
      // With a part chosen the choice of another one is folded.
      if (key(k).evaluate().isEmpty) await see('section-photo.part.add');
      await t.ensureVisible(key(k));
      await tap(t, key(k));
    }

    Future<void> set(String title, String slider, String to) async {
      for (final group in ['Light', 'Detail']) {
        if (key('$title-$slider').evaluate().isEmpty) {
          await see('section-photo.$group');
        }
      }
      await t.ensureVisible(key('$title-$slider'));
      await t.enterText(
          find.descendant(of: key('$title-$slider'), matching: find.byType(TextField)), to);
      await t.testTextInput.receiveAction(TextInputAction.done);
      await wait(t, 200);
    }

    await press(t, LogicalKeyboardKey.keyE);
    await until(t, sharp, 'the photo');
    await press(t, LogicalKeyboardKey.keyM);
    final watch = Stopwatch()..start();
    await see('area-new-sky');
    if (samples.isEmpty) {
      // The drawing has no sky; the rest of the way is the same.
      await wait(t, 1500);
      if (edit().areas.isEmpty) await see('area-new-linear');
      if (edit().areas.isEmpty) await drag([(.5, .1), (.5, .5)]);
    }
    await until(t, () => edit().areas.length == 1, 'the sky');
    time('find the sky: ${watch.elapsedMilliseconds} ms');
    await until(t, sharp, 'the sky in red');
    await shot(t, '40-sky-red');
    await set('area-adjust', 'exposure', '-1');
    await set('area-adjust', 'dehaze', '35');
    await until(t, sharp, 'a darker sky');
    await shot(t, '41-sky-darker');

    await press(t, LogicalKeyboardKey.arrowRight);
    await until(t, sharp, 'the second photo');
    await see('recipe-background');
    await drag(samples.isEmpty
        ? [(.3, .3), (.7, .7)]
        : [(.55, .38), (.88, .85)]);
    await until(t, () => edit().areas.isNotEmpty || find.byType(SnackBar).evaluate().isNotEmpty, 'the subject');
    if (samples.isNotEmpty) expect(edit().areas, hasLength(1));
    await until(t, sharp, 'the blurred background');
    await shot(t, '42-background-blurred');
    await see('area-new-brush');
    await drag([(.2, .2), (.5, .2), (.5, .4)]);
    await until(t, sharp, 'the brush in red');
    await shot(t, '43-brush');
    await see('area-new-radial');
    await drag([(.3, .5), (.45, .7)]);
    await until(t, sharp, 'the circle');
    await shot(t, '44-circle');

    await press(t, LogicalKeyboardKey.arrowRight);
    await press(t, LogicalKeyboardKey.keyH);
    await until(t, sharp, 'the third photo');
    watch.reset();
    await drag([(.3, .885)]);
    await until(t, () => edit().spots.length == 1 && sharp(), 'a covered spot');
    time('cover a spot: ${watch.elapsedMilliseconds} ms');
    watch.reset();
    await drag([(.57, .92), (.63, .85)]);
    await until(t, () => edit().spots.length == 2 && sharp(), 'a rebuilt place');
    time('rebuild a place: ${watch.elapsedMilliseconds} ms');
    await shot(t, '45-spots');

    await press(t, LogicalKeyboardKey.arrowRight);
    await until(t, sharp, 'the fourth photo');
    await see('spots-copy');
    watch.reset();
    await drag([
      (.18, .60), (.26, .70), (.20, .78), (.22, .60), (.28, .50), (.36, .50), //
      (.32, .62), (.39, .66), (.40, .82), (.32, .86), (.32, .70), (.26, .84),
    ]);
    await until(t, () => edit().spots.length == 1 && sharp(), 'the copy');
    time('duplicate: ${watch.elapsedMilliseconds} ms');
    final c = edit().spots.single.points;
    await drag([(c[0], c[1]), (c[0] + .12, c[1] + .02)]);
    await until(t, () => edit().spots.single.points.first != c.first && sharp(), 'the moved copy');
    await shot(t, '46-duplicate');
    await see('spots-remove');
    for (var i = 0; i < 8; i++) {
      await press(t, LogicalKeyboardKey.bracketRight);
    }
    await drag([
      (.17, .60), (.24, .70), (.21, .76), (.20, .62), (.27, .50), (.36, .49), //
      (.40, .66), (.40, .82), (.33, .86), (.33, .60), (.26, .62), (.31, .92),
      (.21, .86), (.18, .76), (.40, .86), (.50, .90),
    ]);
    await until(t, () => edit().spots.length == 2 && sharp(), 'the first one gone');
    await shot(t, '47-moved');

    for (final (kind, name) in [('grass', '48-grass'), ('snow', '49-snow')]) {
      if (kind == 'snow') await press(t, LogicalKeyboardKey.arrowRight);
      await press(t, LogicalKeyboardKey.keyM);
      if (key('area-new-$kind').evaluate().isEmpty) await press(t, LogicalKeyboardKey.keyM);
      await until(t, sharp, 'the photo');
      final before = edit().areas.length;
      watch.reset();
      await see('area-new-$kind');
      if (samples.isEmpty) {
        await wait(t, 1500);
        continue;
      }
      await until(t, () => edit().areas.length > before && sharp(), kind);
      time('find $kind: ${watch.elapsedMilliseconds} ms');
      await shot(t, name);
    }

    // Saved as shown, and the originals stay as they were.
    final to = p.join(tmp.path, 'new');
    Directory(to).createSync();
    for (final photo in s.photos) {
      watch.reset();
      final jpeg = await s.engine.jpeg(photo.jpeg!, s.marksOf(photo).edit, side: 0, quality: 92);
      time('save ${photo.title} in full: ${watch.elapsedMilliseconds} ms, ${jpeg.length ~/ 1000} KB');
      File(p.join(out.path, 'saved ${photo.title}.jpg')).writeAsBytesSync(jpeg);
    }
    expect(sealOf(shoot), seal);
    expect(t.takeException(), isNull);
    await press(t, LogicalKeyboardKey.escape);
  }, timeout: const Timeout(Duration(minutes: 10)));

  testWidgets('speed with many photos', (t) async {
    final many = int.parse(env('PHOTOS_MANY', '400'));
    final shoot = p.join(tmp.path, 'big shoot');
    Directory(shoot).createSync();
    final samples = photoSamples();
    // Half are pairs, half JPEG alone. Each file is a little different, as
    // in a real shoot.
    var bytes = 0;
    for (var i = 0; i < many; i++) {
      final name = p.join(shoot, 'DSC_${'${i + 1}'.padLeft(4, '0')}');
      final List<int> jpeg;
      if (samples.isEmpty) {
        jpeg = jpegPhoto('many $i');
        if (i.isEven) File('$name.NEF').writeAsBytesSync(nefPhoto('many $i'));
      } else {
        final nef = samples[(i ~/ 2) % samples.length];
        jpeg = jpegOfSample(nef) ?? jpegPhoto('many $i');
        if (i.isEven) {
          nef.copySync('$name.NEF');
          File('$name.NEF').writeAsStringSync('copy $i', mode: FileMode.append);
          bytes += File('$name.NEF').lengthSync();
        }
      }
      File('$name.JPG')
        ..writeAsBytesSync(jpeg)
        ..writeAsStringSync('copy $i', mode: FileMode.append);
      bytes += jpeg.length;
    }
    final settings = prefs();
    final folders = NextFolder()..next = shoot;
    await start(t, photosApp(
        root: tmp.path, prefs: settings, bin: FolderBin('none'),
        folders: folders));
    await tap(t, key('start-photos'));
    await until(t, () => key('photos-open-folder').evaluate().isNotEmpty, 'the Photos page');
    time('Computer: ${Platform.operatingSystem}, '
        '${Platform.numberOfProcessors} processors, window '
        '${t.view.physicalSize.width.round()} x '
        '${t.view.physicalSize.height.round()} at '
        '${t.view.devicePixelRatio}');
    time('Folder: $many photos, ${many ~/ 2} of them RAW and JPEG, '
        '${(bytes / 1e9).toStringAsFixed(1)} GB, from '
        '${samples.isEmpty ? 'drawn pictures' : '${samples.length} sample NEF files'}');

    // The machine alone: opening and reading files that are not on the
    // first screen, one after the other.
    final plain = Stopwatch()..start();
    var read = 0;
    for (var i = many - 20; i < many; i++) {
      read += File(p.join(shoot, 'DSC_${'${i + 1}'.padLeft(4, '0')}.JPG'))
          .readAsBytesSync()
          .length;
    }
    time('Only reading 20 files (${read ~/ 1000000} MB), without ClipForge: '
        '${plain.elapsedMilliseconds} ms');

    final watch = Stopwatch()..start();
    await t.tap(key('photos-open-folder'));
    await until(t, () => gridFilled(t), 'the first screen');
    time('First screen: ${watch.elapsedMilliseconds} ms '
        '(goal 5000), ${find.byType(PhotoTile).evaluate().length} small pictures');
    final s = session(t);

    // The next photo while the rest is still being made ready.
    await press(t, LogicalKeyboardKey.enter);
    final busy = await _steps(t, s, 15, until, pause: 0);
    time('Next photo right after opening, as fast as it goes: $busy');
    await s.allDone;
    time('All small pictures made and all files read: '
        '${(watch.elapsedMilliseconds / 1000).toStringAsFixed(1)} s '
        'after opening');
    time('Next photo as fast as it goes: ${await _steps(t, s, 25, until, pause: 0)}');
    time('Next photo, looking at each for a second: '
        '${await _steps(t, s, 20, until, pause: 1000)}');
    s.togglePair();
    await wait(t, 1500);
    time('Next photo, RAW and JPEG side by side, a second each: '
        '${await _steps(t, s, 20, until, pause: 1000)}');
    // Opened a second time: the small pictures are there.
    s.showGrid();
    await wait(t, 300);
    watch.reset();
    unawaited(s.openFolder(shoot));
    await t.pump();
    await until(t, () => !s.scanning && gridFilled(t), 'the second time');
    time('First screen the second time: ${watch.elapsedMilliseconds} ms');
    await s.allDone;
    await tap(t, key('photos-back'));
    await start(t, const SizedBox());
  }, timeout: const Timeout(Duration(minutes: 12)));
}

/// Presses the right arrow [n] times; the time from each press until the
/// large picture (not its small stand-in) is on the screen.
Future<String> _steps(
    WidgetTester t,
    PhotoSession s,
    int n,
    Future<void> Function(WidgetTester, bool Function(), String, {int seconds})
        until,
    {required int pause}) async {
  bool sharp() {
    final panes = find.byType(PhotoPane).evaluate().toList();
    return panes.isNotEmpty &&
        panes.every((e) {
          final file = (e.widget as PhotoPane).file;
          return s.current!.files.any((f) => f.stamp == file.stamp) &&
              find
                  .descendant(
                      of: find.byWidget(e.widget),
                      matching: find.byType(RawImage))
                  .evaluate()
                  .any((r) =>
                      (r.widget as RawImage).image != null &&
                      r.findAncestorWidgetOfExactType<Image>()?.image
                          is! FileImage);
        });
  }

  await until(t, sharp, 'the large picture');
  final took = <int>[];
  for (var i = 0; i < n; i++) {
    if (pause > 0) {
      final end = DateTime.now().add(Duration(milliseconds: pause));
      while (DateTime.now().isBefore(end)) {
        await t.pump(const Duration(milliseconds: 16));
        await Future<void>.delayed(const Duration(milliseconds: 4));
      }
    }
    final watch = Stopwatch()..start();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    await until(t, sharp, 'photo ${i + 1}');
    took.add(watch.elapsedMilliseconds);
  }
  took.sort();
  return 'middle ${took[took.length ~/ 2]} ms, slowest ${took.last} ms, '
      '${took.where((v) => v <= 250).length} of $n within 250 ms (goal)';
}

/// The file window of the system: this file was chosen.
class _ChosenFile extends PlatformDocumentService {
  _ChosenFile(this.path);
  String path;
  @override
  Future<PickedFile?> pickFile(List<String> extensions) async =>
      PickedFile(path, p.basename(path));
}
