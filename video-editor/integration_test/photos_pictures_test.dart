// The website's pictures of the Photos page, taken from the REAL app.
// The photos are drawn: no place and no person.
//
//   python3 tool/make_tour_photos.py build/site-shoot
//   CLIPFORGE_SRC=$PWD SITE_SHOOT=$PWD/build/site-shoot \
//     xvfb-run -a -s "-screen 0 1280x800x24" \
//     flutter test integration_test/photos_pictures_test.dart -d linux
//
// They go to docs/screenshots (photos_*.png).

import 'dart:io';
import 'dart:ui' as ui;

import 'package:clipforge/core/build_info.dart';
import 'package:clipforge/core/photos/photo_edit.dart';
import 'package:clipforge/core/photos/photo_scan.dart';
import 'package:clipforge/ui/app_prefs.dart';
import 'package:clipforge/ui/photos/photo_pane.dart';
import 'package:clipforge/ui/photos/photos_screen.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;

import '../test/photos/photo_support.dart';
import 'photos_support.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  final from = env('SITE_SHOOT', '');
  final out = p.join(env('CLIPFORGE_SRC', '.'), 'docs', 'screenshots');

  testWidgets('the pictures of the Photos page', (t) async {
    final shotKey = GlobalKey();
    final tmp = Directory.systemTemp.createTempSync('cf pictures ');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final shoot = p.join(tmp.path, 'Mountain trip');
    Directory(shoot).createSync();
    for (final f in Directory(from).listSync().whereType<File>()) {
      f.copySync(p.join(shoot, p.basename(f.path)));
    }
    final seal = sealOf(shoot);

    Future<void> wait(int ms) async {
      final end = DateTime.now().add(Duration(milliseconds: ms));
      do {
        await t.pump(const Duration(milliseconds: 16));
        await Future<void>.delayed(const Duration(milliseconds: 5));
      } while (DateTime.now().isBefore(end));
    }

    Future<void> until(bool Function() ok, String what) async {
      final end = DateTime.now().add(const Duration(seconds: 60));
      while (!ok()) {
        if (DateTime.now().isAfter(end)) fail('waited too long for: $what');
        await wait(20);
      }
    }

    Future<void> shot(String name) async {
      await wait(900);
      final box = shotKey.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
      final image = await box.toImage(pixelRatio: 2);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      File(p.join(out, '$name.png'))
          .writeAsBytesSync(png!.buffer.asUint8List());
      image.dispose();
    }

    Finder key(String k) => find.byKey(ValueKey(k));
    Future<void> press(LogicalKeyboardKey k) async {
      await t.sendKeyEvent(k);
      await wait(400);
    }

    await binding.setSurfaceSize(const Size(1280, 800));
    await t.pumpWidget(RepaintBoundary(
        key: shotKey,
        child: photosApp(
            root: tmp.path,
            prefs: MemoryAppPrefs.settled(BuildInfo.current.version),
            bin: FolderBin(p.join(tmp.path, 'bin')),
            folders: NextFolder()..next = shoot)));
    await until(() => key('start-photos').evaluate().isNotEmpty, 'the start');
    await wait(500);
    await t.tap(key('start-photos').first);
    await until(() => find.byType(PhotosScreen).evaluate().isNotEmpty &&
        t.state<PhotosScreenState>(find.byType(PhotosScreen)).session != null,
        'the page');
    final s = t.state<PhotosScreenState>(find.byType(PhotosScreen)).session!;
    await until(() => s.photos.length == 12 && !s.scanning, 'the photos');
    await wait(2500);

    Photo at(int n) => s.photos[n];
    bool sharp() {
      final pane = find.byType(PhotoPane);
      if (pane.evaluate().isEmpty || s.draft.value != null) return false;
      return t.state<PhotoPaneState>(pane.first).drawnEdit(s.current!.jpeg!) ==
          s.marksOf(s.current!).edit;
    }

    for (final (n, stars) in [(0, 5), (1, 4), (2, 5), (4, 3), (5, 5), (6, 4)]) {
      s.click(at(n));
      await press([
        LogicalKeyboardKey.digit3,
        LogicalKeyboardKey.digit4,
        LogicalKeyboardKey.digit5,
      ][stars - 3]);
    }
    s.click(at(3));
    await press(LogicalKeyboardKey.keyX);
    s.click(at(2));
    await shot('photos_grid');

    s.showEdit(at(1));
    await until(sharp, 'the photo');
    await shot('photos_edit_before');
    await s.edit([at(1)], 'Light', (e) => e
        .withValue(PhotoAdjust.shadows, 45)
        .withValue(PhotoAdjust.saturation, 35)
        .withValue(PhotoAdjust.clarity, 20)
        .withValue(PhotoAdjust.exposure, .35));
    await until(sharp, 'the edited photo');
    await shot('photos_edit');

    // The sky, in red.
    final sky = at(8);
    s.showEdit(sky);
    await until(sharp, 'the photo with the sky');
    await press(LogicalKeyboardKey.keyM);
    await t.ensureVisible(key('area-new-sky'));
    await t.tap(key('area-new-sky').first);
    await until(() => s.marksOf(sky).edit.areas.isNotEmpty, 'the sky');
    await until(sharp, 'the sky in red');
    await shot('photos_sky');
    await press(LogicalKeyboardKey.escape);
    await press(LogicalKeyboardKey.escape);
    s.showGrid();
    await wait(600);

    s.click(at(1));
    s.click(at(5), toggle: true);
    await press(LogicalKeyboardKey.keyC);
    await wait(2000);
    await shot('photos_compare');

    // Four of them in a video.
    s.showGrid();
    await wait(600);
    s.click(at(1));
    for (final n in [0, 2, 5]) {
      s.click(at(n), toggle: true);
    }
    await wait(300);
    await t.tap(key('mark-more').first);
    await wait(500);
    await t.tap(key('edits-video').first);
    await until(() => key('video-go').evaluate().isNotEmpty, 'the question');
    await wait(500);
    await t.tap(key('video-go').first);
    await until(() => find.text('DSC_4102-video.jpg').evaluate().isNotEmpty,
        'the photos in the video');
    await wait(3000);
    await t.tap(find.text('DSC_4102-video.jpg').first);
    await wait(2500);
    await shot('photos_in_video');
    expect(sealOf(shoot), seal);
    expect(t.takeException(), isNull);
  }, skip: from.isEmpty, timeout: const Timeout(Duration(minutes: 5)));
}
