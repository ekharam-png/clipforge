// The start page for photos and videos, the tours, a photo of a video
// edited in Photos, and what the side panel, Export and Settings do since
// photos and videos are one app.

import 'dart:io';

import 'package:clipforge/core/editor/editor_controller.dart';
import 'package:clipforge/core/photos/photo_edit.dart';
import 'package:clipforge/core/photos/photo_library.dart';
import 'package:clipforge/core/photos/photo_marker.dart';
import 'package:clipforge/core/photos/photo_store.dart';
import 'package:clipforge/media/photos/photo_save.dart';
import 'package:clipforge/media/photos/photo_sources.dart';
import 'package:clipforge/ui/app_settings.dart';
import 'package:clipforge/ui/editor/clip_panels.dart';
import 'package:clipforge/ui/editor/editor_screen.dart';
import 'package:clipforge/ui/editor/export_dialog.dart';
import 'package:clipforge/ui/editor/preview_view.dart';
import 'package:clipforge/ui/editor/session.dart';
import 'package:clipforge/ui/home/home_screen.dart';
import 'package:clipforge/ui/photos/photo_mark.dart';
import 'package:clipforge/ui/photos/photo_session.dart';
import 'package:clipforge/ui/settings/settings_screen.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../photos/photo_engine_test.dart' show photoFile;
import '../photos/photo_support.dart' show jpegPhoto;
import 'fakes.dart';

Finder key(String k) => find.byKey(ValueKey(k));

EditorSession sessionOf(WidgetTester t) =>
    t.widget<PreviewView>(find.byType(PreviewView)).session;

void main() {
  setUpAll(loadFonts);
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('cf start '));
  tearDown(() => tmp.deleteSync(recursive: true));

  /// The start page of a computer with a Photos page.
  Future<Fakes> start(WidgetTester t, Fakes fakes,
      {List<String> folders = const [], Size size = desktop}) async {
    useScreen(t, size);
    final data = p.join(tmp.path, 'marks');
    await t.runAsync(() async {
      if (folders.isEmpty) return;
      final marker = PhotoMarker(PhotoLibraryData.fresh());
      for (final f in folders) {
        marker.openedFolder(PhotoFolder(f));
        await Future<void>.delayed(const Duration(milliseconds: 3));
      }
      await PhotoStore(data).save(marker.data);
    });
    await t.pumpWidget(fakes.app(ProviderScope(
      overrides: [
        photosSupportedProvider.overrideWithValue(true),
        photoDataDirProvider.overrideWithValue(() async => data),
      ],
      child: const HomeScreen(),
    )));
    for (var i = 0; i < 20; i++) {
      await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await t.pump(const Duration(milliseconds: 50));
    }
    return fakes;
  }

  group('start page', () {
    testWidgets('areas for photos and videos; Recent marks each kind and can '
        'show one of them', (t) async {
      final shoot = p.join(tmp.path, 'Wedding');
      Directory(shoot).createSync();
      final onlyPhotos = sampleProject(id: 'p2', name: 'Slides').copyWith(
          clips: [
            for (var i = 0; i < 12; i++) photoClip('c$i', '/photos/$i.jpg'),
          ],
          audio: const [], titles: const []);
      final fakes = await start(
          t, Fakes(projects: [sampleProject(), onlyPhotos]),
          folders: [shoot]);
      expect(key('start-photos'), findsOneWidget);
      expect(key('start-photos-last'), findsOneWidget);
      expect(find.text('New video'), findsOneWidget);
      expect(find.textContaining('Video from 12 photos'), findsOneWidget);
      expect(key('recent-folder $shoot'), findsOneWidget);
      expect(find.textContaining('Photo folder'), findsWidgets);
      await fakes.screenshot(t, 'start_photos_and_videos');

      await t.tap(key('recent-photos'));
      await t.pumpAndSettle();
      expect(find.text('Summer trip'), findsNothing);
      expect(key('recent-folder $shoot'), findsOneWidget);
      await t.tap(key('recent-videos'));
      await t.pumpAndSettle();
      expect(find.text('Summer trip'), findsOneWidget);
      expect(key('recent-folder $shoot'), findsNothing);
      expect(t.takeException(), isNull);
    });

    testWidgets('a phone says that photos are for Windows and Mac only',
        (t) async {
      useScreen(t, phone);
      await t.pumpWidget(Fakes().app(const HomeScreen()));
      await t.pumpAndSettle();
      expect(key('photos-elsewhere'), findsOneWidget);
      expect(key('start-photos'), findsNothing);
    });

    testWidgets('a video left with nothing in it is not kept', (t) async {
      final fakes = await start(t, Fakes());
      await t.tap(find.text('New video'));
      await t.pumpAndSettle();
      expect(find.byType(EditorScreen), findsOneWidget);
      expect(fakes.store.projects, hasLength(1));
      await t.tap(find.byTooltip('Back to the start page'));
      await t.pumpAndSettle();
      expect(find.byType(EditorScreen), findsNothing);
      expect(fakes.store.projects, isEmpty);
    });

    testWidgets('Make a short shows pictures and can be cancelled', (t) async {
      final fakes = await start(t, Fakes(projects: [
        sampleProject(), sampleProject(id: 'p2', name: 'Garden'), //
      ]));
      await t.tap(key('start-short'));
      await t.pumpAndSettle();
      expect(key('short-from-p1'), findsOneWidget);
      await fakes.screenshot(t, 'short_which_video');
      await t.tap(find.descendant(
          of: key('short-choose-project'), matching: find.text('Cancel')));
      await t.pumpAndSettle();
      expect(key('short-choose-project'), findsNothing);
      expect(find.byType(EditorScreen), findsNothing);
    });
  });

  group('a photo of a video, edited in Photos', () {
    test('it changes wherever it is, in one undo step', () {
      final start = sampleProject().copyWith(clips: [
        photoClip('a', '/v/one.jpg'), photoClip('b', '/v/two.jpg'), //
        photoClip('c', '/v/one.jpg').copyWith(brightness: .2),
      ]);
      final editor = EditorController(start);
      addTearDown(editor.dispose);
      editor.replacePhoto('/v/one.jpg', '/v/one-2.jpg', width: 600, height: 900);
      expect([for (final c in editor.project.clips) c.path],
          ['/v/one-2.jpg', '/v/two.jpg', '/v/one-2.jpg']);
      expect(editor.project.clips.last.brightness, .2);
      expect(editor.project.clips.first.width, 600);
      expect(editor.project.clips.first.durationMs,
          start.clips.first.durationMs);
      expect(editor.history.last.label, 'Edited a photo in Photos');
      editor.undo();
      expect(editor.project.clips.first.path, '/v/one.jpg');
      expect(editor.canUndo, isFalse);
    });

    test('a copy remembers its photo and its edits, in the folder of the '
        'video', () async {
      final shoot = Directory(p.join(tmp.path, 'Shoot'))..createSync();
      final own = Directory(p.join(tmp.path, 'video'))..createSync();
      final original = File(p.join(shoot.path, 'A.JPG'))
        ..writeAsBytesSync(jpegPhoto('a'));
      final copy = p.join(own.path, 'A-video.jpg');
      final edit = PhotoEdit.none.withValue(PhotoAdjust.shadows, 30);
      expect(await photoSourceOf(copy), isNull);
      final made = SavedPhotos()
        ..saved.add(copy)
        ..of[copy] = PhotoToSave(photoFile(original), edit);
      await notePhotoSources(own.path, made);
      final source = (await photoSourceOf(copy))!;
      expect(source.path, original.path);
      expect(source.edit.toJson(), edit.toJson());
      expect(shoot.listSync(), hasLength(1), reason: 'nothing next to it');
      original.deleteSync();
      expect(await photoSourceOf(copy), isNull);
    });
  });

  group('side panel', () {
    testWidgets('a click on an item moves the playhead only when it is not '
        'on it', (t) async {
      await openEditor(t, const Size(1700, 800));
      final s = sessionOf(t);
      s.playback.seek(2500);
      await t.pumpAndSettle();
      for (final block in ['clip-a', 'title-t1', 'audio-m1']) {
        await t.tap(key(block));
        await t.pumpAndSettle();
        expect(s.playback.positionMs, 2500, reason: block);
      }
      s.playback.seek(17000);
      await t.pumpAndSettle();
      await t.tap(key('title-t1'));
      await t.pumpAndSettle();
      expect(s.playback.positionMs, lessThan(4000));
    });

    testWidgets('the photo seconds come first', (t) async {
      final fakes = await openEditor(t, desktop);
      final s = sessionOf(t);
      await t.tap(key('clip-b'));
      await t.pumpAndSettle();
      expect(find.byType(PhotoSecondsPanel), findsOneWidget);
      expect(t.getTopLeft(key('photo-seconds')).dy,
          lessThan(t.getTopLeft(find.text('Look')).dy));
      // Only what a photo can have.
      expect(find.text('Speed'), findsNothing);
      await t.tap(find.text('5 s'));
      await t.pumpAndSettle();
      expect(s.project.clips[1].durationMs, 5000);
      await fakes.screenshot(t, 'editor_desktop_photo');
    });

    testWidgets('Look says 0 where nothing is changed', (t) async {
      await openEditor(t, desktop);
      await t.tap(key('clip-a'));
      await t.pumpAndSettle();
      await openClipTool(t, desktop, 'Look');
      final names = ['Exposure', 'Contrast', 'Temperature', 'Saturation'];
      var y = 0.0;
      for (final n in names) {
        final at = t.getTopLeft(find.text(n)).dy;
        expect(at, greaterThan(y), reason: n);
        y = at;
      }
      expect(find.text('0'), findsNWidgets(names.length));
    });
  });

  group('Export', () {
    testWidgets('first only the question; the answer is remembered; Escape '
        'closes it', (t) async {
      final fakes = await openEditor(t, desktop, missingFiles: const {});
      Future<void> open() async {
        await t.tap(find.widgetWithText(FilledButton, 'Export'));
        await t.pumpAndSettle();
        expect(find.byType(ExportDialog), findsOneWidget);
      }

      await open();
      expect(find.text('Where is it going?'), findsOneWidget);
      expect(find.text('Video size'), findsNothing);
      expect(find.text('Frames per second'), findsNothing);
      expect(
          t.widget<FilledButton>(find.widgetWithText(FilledButton, 'Export').last)
              .onPressed,
          isNull);
      await fakes.screenshot(t, 'export_question_desktop');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(find.byType(ExportDialog), findsNothing);

      await open();
      await t.tap(key('export-dest-facebook'));
      await t.pumpAndSettle();
      expect(find.text('Frames per second'), findsNothing);
      await fakes.screenshot(t, 'export_facebook_desktop');
      await t.tap(find.widgetWithText(FilledButton, 'Export').last);
      await t.pump();
      await t.pump();
      fakes.engine.jobs.last.finish(fakes.engine.lastExportPath!);
      await t.pumpAndSettle();
      expect(await fakes.prefs.text(kExportToText), startsWith('facebook'));
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(find.byType(ExportDialog), findsNothing);

      await open();
      expect(
          t.widget<FilledButton>(find.widgetWithText(FilledButton, 'Export').last)
              .onPressed,
          isNotNull);
    });
  });

  testWidgets('Settings: General, Photos, Videos; the photo size and name '
      'are remembered', (t) async {
    useScreen(t, const Size(1000, 1400));
    final fakes = Fakes()..photos = true;
    await t.pumpWidget(fakes.app(Builder(
        builder: (context) => TextButton(
            onPressed: () => openSettings(context), child: const Text('go')))));
    await t.tap(find.text('go'));
    await t.pumpAndSettle();
    final order = [
      for (final h in ['General', 'Photos', 'Videos'])
        t.getTopLeft(find.text(h).first).dy,
    ];
    expect(order, [...order]..sort());
    await t.enterText(
        find.descendant(
            of: key('settings-photo-mark'), matching: find.byType(EditableText)),
        'My Studio');
    await t.pumpAndSettle();
    expect(await fakes.prefs.text(kPhotoMarkText), 'My Studio');
    await fakes.screenshot(t, 'settings_photos_and_videos');
  });

  test('the name for the corner of a photo', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    expect(await drawPhotoMark('  '), isNull);
    final mark = (await drawPhotoMark('My Studio'))!;
    expect(mark.cover.length, mark.width * mark.height);
    expect(mark.width, greaterThan(mark.height));
    expect(mark.cover.reduce((a, b) => a > b ? a : b), greaterThan(200));
    expect(mark.cover, isA<Uint8List>());
  });
}
