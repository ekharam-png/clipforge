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

import 'package:clipforge/core/photos/photo_library.dart';
import 'package:clipforge/core/photos/photo_scan.dart';
import 'package:clipforge/ui/app_prefs.dart';
import 'package:clipforge/core/build_info.dart';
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
import 'package:path/path.dart' as p;

import '../test/photos/photo_samples.dart';
import '../test/photos/photo_support.dart';
import 'photos_support.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  final shotKey = GlobalKey();
  late Directory tmp;
  final out = Directory(env('PHOTOS_OUT',
      p.join(Directory.systemTemp.path, 'clipforge-photos')))
    ..createSync(recursive: true);
  final times = StringBuffer();
  void time(String line) {
    debugPrint('PHOTOS: $line');
    times.writeln(line);
    File(p.join(out.path, 'times.txt')).writeAsStringSync('$times');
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

  Finder key(String k) => find.byKey(ValueKey(k));
  Future<void> tap(WidgetTester t, Finder f) async {
    // (A menu row with a check box passes its key on to its inside.)
    expect(f, findsAtLeast(1));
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

    // Off until it is turned on in Settings.
    await start(t, app('first'));
    expect(key('start-photos'), findsNothing);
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
      await settings.setFlag('photosOn');
      await start(t, app('first, on'));
    } else {
      await t.ensureVisible(key('settings-photos'));
      await wait(t, 300);
      await tap(t, key('settings-photos'));
      await shot(t, '01 the setting');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await wait(t, 400);
    }
    await shot(t, '02 start page');
    await tap(t, key('start-photos'));
    await until(t, () => screen(t).session != null, 'the Photos page');
    await shot(t, '03 no folder yet');

    await tap(t, key('photos-open-folder'));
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
    await tap(t, key('start-photos'));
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
    final settings = prefs()..flags.add('photosOn');
    final folders = NextFolder()..next = shoot;
    await start(t, photosApp(
        root: tmp.path, prefs: settings, bin: FolderBin('none'),
        folders: folders));
    await tap(t, key('start-photos'));
    await until(t, () => screen(t).session != null, 'the Photos page');
    time('Computer: ${Platform.operatingSystem}, '
        '${Platform.numberOfProcessors} processors, window '
        '${t.view.physicalSize.width.round()} x '
        '${t.view.physicalSize.height.round()} at '
        '${t.view.devicePixelRatio}');
    time('Folder: $many photos, ${many ~/ 2} of them RAW and JPEG, '
        '${(bytes / 1e9).toStringAsFixed(1)} GB, from '
        '${samples.isEmpty ? 'drawn pictures' : '${samples.length} sample NEF files'}');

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
