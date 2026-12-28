// "Inspect my video for Instagram" in the REAL app: real media_kit (libmpv)
// players, the real ProcessMediaEngine (system ffmpeg / ffprobe), a real
// file-backed ProjectStore and a 130 s talk-like video made on the spot.
// Only the file dialogs, the folder chooser and the share sheet are
// replaced.
//
// Linux, headless:
//   PARTS_OUT=/tmp/parts E2E_NULL_AO=1 LIBGL_ALWAYS_SOFTWARE=1 \
//     xvfb-run -a -s "-screen 0 1280x900x24" \
//     flutter test integration_test/instagram_parts_app_test.dart -d linux
//
// Two runs of the app:
//  - computer (1280 x 800): File > Inspect for Instagram…, the proposals,
//    Check the cuts, a cut played, moved and put back to the nearest pause,
//    moved again, Make the parts; the files on disk are measured.
//  - phone size (390 x 844, no menu bar, a file service and a share sheet
//    like a phone's): every way in to the window (More, the Export window
//    with Instagram, Shorts and WhatsApp, the suggestion line), then the
//    parts upright and small, and "Next part" of the share stepper.
//
// Pictures go to $PARTS_SHOTS (default: $PARTS_OUT/shots); the media of the
// run is under $PARTS_OUT and is deleted at the end unless PARTS_KEEP=1.
// Lines to look for in the output: PARTS:.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:clipforge/core/build_info.dart';
import 'package:clipforge/core/storage/project_store.dart';
import 'package:clipforge/core/update/update_info.dart';
import 'package:clipforge/media/processed_sound_cache.dart';
import 'package:clipforge/ui/about.dart';
import 'package:clipforge/ui/app.dart';
import 'package:clipforge/ui/app_prefs.dart';
import 'package:clipforge/ui/claude/claude_helper.dart';
import 'package:clipforge/ui/editor/preview_view.dart';
import 'package:clipforge/ui/editor/session.dart';
import 'package:clipforge/ui/playback/media_kit_backend.dart';
import 'package:clipforge/ui/playback/timeline_player.dart';
import 'package:clipforge/ui/publish_service.dart';
import 'package:clipforge/ui/services.dart';
import 'package:clipforge/ui/speech/speech_service.dart';
import 'package:clipforge/ui/update/update_controller.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path/path.dart' as p;

void log(String m) => debugPrint('PARTS: $m');

/// The file dialogs of a computer ([desktop]) or the fixed places of a
/// phone.
class FixtureFiles implements FileService {
  FixtureFiles(this.dir, {required this.desktop});
  final String dir;
  final bool desktop;
  List<PickedFile> media = [];

  @override
  Future<List<PickedFile>> pickMedia() async => media;
  @override
  Future<List<PickedFile>> pickAudio() async => const [];
  @override
  bool get canChooseSaveLocation => desktop;
  @override
  Future<String?> chooseSavePath(String fileName) async => p.join(dir, fileName);
  @override
  Future<String> appExportPath(String fileName) async => p.join(dir, fileName);
  @override
  Future<String?> saveCopy(String sourcePath, String fileName) async => null;
}

/// The folder chooser, the gallery and the share sheet: [folder] for
/// everything, and what was shared is written down.
class FixturePublish implements PublishService {
  FixturePublish(this.folder, {required this.phone});
  final String folder;
  final bool phone;
  final List<List<String>> shares = [];
  final List<String> album = [];
  final List<String> shown = [];

  @override
  bool get canShare => phone;
  @override
  Future<String?> chooseFolder({String title = kChooseKitFolder}) async => folder;
  @override
  Future<String> appKitFolder(String name) async => folder;
  @override
  Future<String?> saveToAlbum(String path, String album) async {
    this.album.add(path);
    return 'Movies/$album';
  }

  @override
  Future<void> showInFolder(String path) async => shown.add(path);
  @override
  Future<void> openUrl(String url) async {}
  @override
  Future<bool> share(List<String> paths, {String? text, String? subject}) async {
    shares.add(paths);
    return true;
  }
}

/// The real media_kit backend, with a null audio output where asked.
class NullAoBackend implements PlayerBackend {
  final MediaKitBackend inner = const MediaKitBackend();

  static void _useNullAudio(TimelinePlayer player) {
    if (Platform.environment['E2E_NULL_AO'] != '1') return;
    ((player as MediaKitTimelinePlayer).player.platform as NativePlayer)
        .setProperty('ao', 'null');
  }

  @override
  TimelinePlayer createVideoPlayer() {
    final player = inner.createVideoPlayer();
    _useNullAudio(player);
    return player;
  }

  @override
  TimelinePlayer createAudioPlayer() {
    final player = inner.createAudioPlayer();
    _useNullAudio(player);
    return player;
  }

  @override
  Widget buildVideoSurface(TimelinePlayer videoPlayer) =>
      inner.buildVideoSurface(videoPlayer);
}

Future<Map<String, dynamic>> ffprobe(String path) async {
  final r = await Process.run('ffprobe', [
    '-v', 'error', '-print_format', 'json', '-show_format', '-show_streams', path, //
  ]);
  if (r.exitCode != 0) fail('ffprobe $path\n${r.stderr}');
  return jsonDecode(r.stdout as String) as Map<String, dynamic>;
}

/// "0:47.5" or "1:02" in milliseconds.
int lengthMs(String text) {
  final m = RegExp(r'^(\d+):(\d\d)(?:\.(\d))?$').firstMatch(text.trim())!;
  return int.parse(m[1]!) * 60000 +
      int.parse(m[2]!) * 1000 +
      int.parse(m[3] ?? '0') * 100;
}

Finder key(String k) => find.byKey(ValueKey(k));

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Frames are drawn in real time, like in the running app.
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  final outEnv = Platform.environment['PARTS_OUT'];
  final out = outEnv != null
      ? (Directory(outEnv)..createSync(recursive: true))
      : Directory.systemTemp.createTempSync('clipforge_parts_');
  final shots = Directory(
      Platform.environment['PARTS_SHOTS'] ?? p.join(out.path, 'shots'))
    ..createSync(recursive: true);
  final talk = p.join(out.path, 'fixtures', 'talk.mp4');

  setUpAll(() async {
    MediaKit.ensureInitialized();
    Directory(p.dirname(talk)).createSync(recursive: true);
    // "Talk": a 220 Hz tone for 2.6 s, then 0.5 s of nothing, over a faint
    // hiss; 130 s. One longer pause from 21.7 s to 24.8 s.
    const sound = "0.4*sin(2*PI*220*t)*lt(mod(t,3.1),2.6)"
        "*(1-between(t,21.7,24.8))+0.002*sin(2*PI*1370*t)";
    final r = await Process.run('ffmpeg', [
      '-hide_banner', '-y', //
      '-f', 'lavfi', '-i', 'testsrc2=size=640x360:rate=25:duration=130',
      '-f', 'lavfi', '-i', "aevalsrc='$sound':s=44100:d=130",
      '-c:v', 'libx264', '-preset', 'ultrafast', '-pix_fmt', 'yuv420p',
      '-g', '25', '-c:a', 'aac', '-b:a', '96k', '-shortest', talk,
    ]);
    if (r.exitCode != 0) fail('ffmpeg could not make the talk\n${r.stderr}');
  });

  tearDownAll(() {
    if (Platform.environment['PARTS_KEEP'] == '1') return;
    for (final e in out.listSync()) {
      // The pictures stay when they are inside the run's folder.
      if (p.equals(e.path, shots.path)) continue;
      e.deleteSync(recursive: true);
    }
  });

  /// One run of the app. Returns nothing; [body] drives it.
  Future<void> runApp(
    WidgetTester tester, {
    required String name,
    required Size size,
    required bool phone,
    required Future<void> Function(
            EditorSession s,
            FixturePublish publish,
            String partsDir,
            Future<void> Function(int) wait,
            Future<void> Function(bool Function(), String, {int timeoutMs})
                waitFor,
            Future<void> Function(String) shot,
            Future<void> Function(String) tapKey)
        body,
  }) async {
    final run = Directory(p.join(out.path, name));
    if (run.existsSync()) run.deleteSync(recursive: true);
    run.createSync(recursive: true);
    final partsDir = p.join(run.path, 'parts');
    Directory(partsDir).createSync();
    final files = FixtureFiles(run.path, desktop: !phone)
      ..media = [PickedFile(talk, 'talk.mp4')];
    final publish = FixturePublish(partsDir, phone: phone);
    final shotKey = GlobalKey();
    // The size of the picture and the size the app is told (MediaQuery).
    await binding.setSurfaceSize(size);
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(() async {
      tester.view.reset();
      await binding.setSurfaceSize(null);
    });

    Future<void> wait(int ms) => tester.pump(Duration(milliseconds: ms));
    Future<void> waitFor(bool Function() ok, String what,
        {int timeoutMs = 20000}) async {
      final sw = Stopwatch()..start();
      while (!ok()) {
        if (sw.elapsedMilliseconds > timeoutMs) fail('Timed out: $what');
        await wait(50);
      }
    }

    Future<void> shot(String shotName) async {
      try {
        final boundary = shotKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
        final image = await boundary.toImage();
        final bytes = await tester
            .runAsync(() => image.toByteData(format: ui.ImageByteFormat.png));
        File(p.join(shots.path, '$shotName.png'))
            .writeAsBytesSync(bytes!.buffer.asUint8List());
        image.dispose();
        log('picture $shotName.png');
      } catch (e) {
        log('picture $shotName failed: $e');
      }
    }

    Future<void> tapKey(String k) async {
      expect(key(k), findsOneWidget, reason: k);
      if (key(k).hitTestable().evaluate().isEmpty) {
        await tester.ensureVisible(key(k));
        await wait(350);
      }
      await tester.tap(key(k));
      await wait(350);
    }

    final prefs = MemoryAppPrefs.settled('1.20.0', suggestions: phone);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        projectStoreProvider.overrideWith(
            (ref) => ProjectStore.atPath(p.join(run.path, 'store'))),
        fileServiceProvider.overrideWithValue(files),
        publishServiceProvider.overrideWithValue(publish),
        playerBackendProvider.overrideWithValue(NullAoBackend()),
        appPrefsProvider.overrideWithValue(prefs),
        processedSoundCacheProvider.overrideWithValue(FileProcessedSoundCache(
            () async => p.join(run.path, 'media'))),
        speechServiceProvider.overrideWithValue(DesktopSpeechService(
            rootDir: p.join(run.path, 'ClipForge'),
            projectsDir: p.join(run.path, 'store'))),
        // Nothing is asked of the internet: this build is the newest.
        buildInfoProvider.overrideWithValue(const BuildInfo(
            version: '1.20.0', buildNumber: '200', channel: 'ci')),
        updateFetcherProvider.overrideWithValue(() async => const UpdateInfo(
            version: '1.20.0',
            build: 200,
            notesUrl: 'https://example.org/releases/tag/v1.20.0')),
        claudeHelperProvider.overrideWithValue(ClaudeHelperService(
            build: const BuildInfo(version: '1.20.0', buildNumber: '200'),
            environment: {
              ...Platform.environment,
              'XDG_DATA_HOME': p.join(run.path, 'xdg-data'),
            })),
      ],
      child: RepaintBoundary(key: shotKey, child: const ClipForgeApp()),
    ));
    await waitFor(() => find.text('New video').evaluate().isNotEmpty,
        'the start page');
    await tester.tap(find.text('New video').first);
    await waitFor(
        () => find.text('Add videos or photos').evaluate().isNotEmpty,
        'the empty editor');
    final s = tester.widget<PreviewView>(find.byType(PreviewView)).session;
    await tester.tap(find.text('Add videos or photos'));
    await waitFor(() => s.project.clips.length == 1, 'the talk in the project',
        timeoutMs: 60000);
    await wait(800);
    final clip = s.project.clips.single;
    expect(clip.hasAudio, isTrue);
    expect(clip.durationMs, closeTo(130000, 200));
    s.editor.rename('Ski day');
    await wait(300);
    log('$name: project "${s.project.name}" with one clip of '
        '${clip.durationMs} ms (${clip.width} x ${clip.height}), nothing '
        'selected: ${s.selectedClip == null}');
    await body(s, publish, partsDir, wait, waitFor, shot, tapKey);
  }

  String textOf(WidgetTester tester, String k) {
    final w = tester.widget(key(k));
    if (w is Text) return w.data!;
    return tester
        .widget<Text>(find.descendant(of: key(k), matching: find.byType(Text)))
        .data!;
  }

  /// The window is open and has listened: the proposals are there.
  Future<void> proposalsShown(
      WidgetTester tester,
      Future<void> Function(bool Function(), String, {int timeoutMs})
          waitFor) async {
    await waitFor(() => key('parts-title').evaluate().isNotEmpty,
        'the Inspect window');
    expect(textOf(tester, 'parts-title'), 'Inspect my video for Instagram');
    await waitFor(() => key('parts-choice-one_minute').evaluate().isNotEmpty,
        'the proposals (listening with the real ffmpeg)',
        timeoutMs: 120000);
    // Really listened to: no "could not be listened to" line.
    expect(key('parts-not-heard'), findsNothing);
  }

  /// The parts in [dir]: names in order, with length and picture size.
  Future<List<({String name, int ms, int width, int height, bool sound})>>
      partsOnDisk(WidgetTester tester, String dir) async {
    final names = [
      for (final e in Directory(dir).listSync())
        if (e is File) p.basename(e.path),
    ]..sort();
    final list = <({String name, int ms, int width, int height, bool sound})>[];
    for (final n in names) {
      final j = (await tester.runAsync(() => ffprobe(p.join(dir, n))))!;
      final streams = (j['streams'] as List).cast<Map<String, dynamic>>();
      final v = streams.firstWhere((x) => x['codec_type'] == 'video');
      list.add((
        name: n,
        ms: (double.parse('${(j['format'] as Map)['duration']}') * 1000).round(),
        width: v['width'] as int,
        height: v['height'] as int,
        sound: streams.any((x) => x['codec_type'] == 'audio'),
      ));
    }
    return list;
  }

  testWidgets('computer: File > Inspect for Instagram…, the cuts, the parts',
      (tester) async {
    await runApp(tester,
        name: 'computer',
        size: const Size(1280, 800),
        phone: false, body: (s, publish, partsDir, wait, waitFor, shot, tapKey) async {
      final before = jsonEncode(s.project.toJson());
      final steps = s.editor.history.length;

      // File > Inspect for Instagram…, where 1.19.0 has its exports.
      await tester.tap(find.widgetWithText(SubmenuButton, 'File'));
      await wait(400);
      expect(find.text('Inspect for Instagram…'), findsOneWidget);
      expect(key('menu-export-several'), findsOneWidget);
      await shot('1-computer-file-menu');
      await tester.tap(key('menu-inspect-instagram'));
      await proposalsShown(tester, waitFor);
      final one = textOf(tester, 'parts-lengths-one_minute');
      log('computer: one-minute proposal: $one');
      for (final k in ['natural', 'longer']) {
        if (key('parts-lengths-$k').evaluate().isNotEmpty) {
          log('computer: proposal $k: ${textOf(tester, 'parts-lengths-$k')}');
        }
      }
      expect(one, startsWith('3 parts: '));
      final proposed = [
        for (final t in one.substring('3 parts: '.length).split(', '))
          lengthMs(t),
      ];
      expect(proposed.reduce((a, b) => a + b), closeTo(130000, 200));
      expect(proposed.every((ms) => ms < 60000), isTrue);
      await shot('2-computer-proposals');

      // Check the cuts.
      await tapKey('parts-next');
      expect(key('cut-card-0'), findsOneWidget);
      expect(key('cut-card-1'), findsOneWidget);
      expect(key('cut-card-2'), findsNothing);
      final line0 = textOf(tester, 'cut-line-0');
      log('computer: ${textOf(tester, 'cut-line-0')}; '
          '${textOf(tester, 'cut-line-1')}');
      expect(line0, contains('Clear pause'));
      expect(lengthMs(textOf(tester, 'part-length-0')), proposed[0]);

      // Play the first cut with the real player, and stop it.
      await tapKey('cut-play-0');
      await wait(1200);
      final playing = s.playback.playing;
      await tapKey('cut-play-0');
      await wait(300);
      log('computer: Play at cut 1 played: $playing; stopped: '
          '${!s.playback.playing}');
      expect(playing, isTrue);
      expect(s.playback.playing, isFalse);

      // Move the first cut 0.5 s later: part 1 grows, part 2 shrinks, and
      // the cut is no longer in the pause.
      await tapKey('cut-nudge-0-p500');
      expect(lengthMs(textOf(tester, 'part-length-0')), proposed[0] + 500);
      expect(lengthMs(textOf(tester, 'part-length-1')), proposed[1] - 500);
      final moved = textOf(tester, 'cut-line-0');
      log('computer: after +0.5 s: $moved');
      expect(moved, isNot(line0));
      await shot('3-computer-cut-moved');
      // Nearest pause puts it back into a pause.
      await tapKey('cut-to-pause-0');
      expect(textOf(tester, 'cut-line-0'), contains('Clear pause'));
      // And 0.1 s earlier, for good: the files must follow.
      final atPause = lengthMs(textOf(tester, 'part-length-0'));
      await tapKey('cut-nudge-0-m100');
      final want = [
        for (var i = 0; i < 3; i++) lengthMs(textOf(tester, 'part-length-$i')),
      ];
      expect(want[0], atPause - 100);
      expect(want.reduce((a, b) => a + b), closeTo(130000, 200));
      log('computer: the parts will be ${want.join(', ')} ms; '
          '${textOf(tester, 'parts-names')}');
      expect(textOf(tester, 'parts-names'),
          contains('"Ski day, part 1 of 3.mp4"'));

      // Make the parts, with the real ffmpeg.
      expect(find.text('Make 3 parts'), findsOneWidget);
      final clock = Stopwatch()..start();
      await tapKey('parts-make');
      await waitFor(
          () =>
              key('parts-done').evaluate().isNotEmpty ||
              key('parts-error').evaluate().isNotEmpty ||
              key('parts-progress-label').evaluate().isNotEmpty,
          'making to start');
      if (key('parts-progress-label').evaluate().isNotEmpty) {
        log('computer: progress says "${textOf(tester, 'parts-progress-label')}"');
      }
      await waitFor(
          () =>
              key('parts-done').evaluate().isNotEmpty ||
              key('parts-error').evaluate().isNotEmpty,
          'the parts to be made',
          timeoutMs: 600000);
      if (key('parts-error').evaluate().isNotEmpty) {
        fail('making the parts failed: ${textOf(tester, 'parts-error')}');
      }
      await shot('4-computer-parts-made');
      final made = await partsOnDisk(tester, partsDir);
      for (final f in made) {
        log('computer: file "${f.name}" ${f.ms} ms, ${f.width} x ${f.height}, '
            'sound: ${f.sound}');
      }
      log('computer: 3 parts made in ${clock.elapsedMilliseconds} ms');
      expect([for (final f in made) f.name], [
        'Ski day, part 1 of 3.mp4',
        'Ski day, part 2 of 3.mp4',
        'Ski day, part 3 of 3.mp4',
      ]);
      for (final (i, f) in made.indexed) {
        expect(f.ms, lessThan(60000), reason: f.name);
        expect(f.ms, closeTo(want[i], 150), reason: f.name);
        // "Full quality (1080p)", in the video's own shape (16:9).
        expect((f.width, f.height), (1920, 1080), reason: f.name);
        expect(f.sound, isTrue, reason: f.name);
      }
      expect(textOf(tester, 'parts-file-0'), contains('part 1 of 3'));
      // A computer: Show in folder, no share stepper.
      expect(key('parts-share'), findsNothing);
      await tapKey('parts-folder');
      expect(publish.shown, isNotEmpty);

      // The project is as it was: no step in History, same content.
      await tapKey('parts-close');
      await wait(300);
      expect(key('parts-title'), findsNothing);
      expect(s.editor.history.length, steps);
      expect(jsonEncode(s.project.toJson()), before);
      log('computer: the project is unchanged, History has no new step');
    });
  });

  testWidgets('phone size: every way in, upright small parts, Next part',
      (tester) async {
    // No menu bar in the window, as on a phone.
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await runApp(tester,
          name: 'phone',
          size: const Size(390, 844),
          phone: true, body: (s, publish, partsDir, wait, waitFor, shot, tapKey) async {
        expect(find.byType(SubmenuButton), findsNothing);
        expect(s.selectedClip, isNull);
        Future<void> closeWindow() async {
          await tapKey('parts-close-x');
          await wait(400);
          expect(key('parts-title'), findsNothing);
        }

        // (a) More > Inspect my video for Instagram.
        await tapKey('tool-more');
        expect(key('more-inspectInstagram'), findsOneWidget);
        await shot('5-phone-more');
        await tapKey('more-inspectInstagram');
        await proposalsShown(tester, waitFor);
        log('phone (a) More: ${textOf(tester, 'parts-lengths-one_minute')}');
        await shot('6-phone-proposals');
        await closeWindow();

        // (b) The Project menu at the top has no such item.
        await tapKey('project-menu');
        expect(find.textContaining('Instagram'), findsNothing);
        await tester.tapAt(const Offset(20, 500));
        await wait(400);

        // (c) Export > Shorts and WhatsApp: the button. (d) Instagram and
        // a video over a minute: the suggestion line, with the button in it.
        for (final id in ['shorts', 'whatsapp', 'instagram']) {
          await tester.tap(find.widgetWithText(FilledButton, 'Export'));
          await waitFor(
              () => find.text('Where is it going?').evaluate().isNotEmpty,
              'the Export window');
          // Nothing was exported yet, so nothing is chosen (1.19.0).
          expect(key('export-inspect-instagram'), findsNothing);
          await tapKey('export-dest-$id');
          expect(key('export-inspect-instagram'), findsOneWidget);
          expect(key('export-parts-note'),
              id == 'instagram' ? findsOneWidget : findsNothing);
          if (id == 'instagram') {
            expect(find.textContaining('This video is 2:10 long'),
                findsOneWidget);
          }
          await tester.ensureVisible(key('export-inspect-instagram'));
          await wait(300);
          if (id != 'shorts') await shot('7-phone-export-$id');
          await tapKey('export-inspect-instagram');
          expect(find.text('Where is it going?'), findsNothing);
          await proposalsShown(tester, waitFor);
          log('phone (${id == 'instagram' ? 'd' : 'c'}) Export > $id: the '
              'window opened');
          if (id != 'instagram') await closeWindow();
        }

        // From the last one: check the cuts, upright and small, make.
        await tapKey('parts-next');
        await tapKey('cut-nudge-1-m500');
        await tapKey('parts-shape-upright');
        await tapKey('parts-size-small');
        final want = [
          for (var i = 0; i < 3; i++)
            lengthMs(textOf(tester, 'part-length-$i')),
        ];
        await tester.ensureVisible(key('cut-card-0'));
        await wait(300);
        await shot('8-phone-check-the-cuts');
        final clock = Stopwatch()..start();
        await tapKey('parts-make');
        await waitFor(
            () =>
                key('parts-done').evaluate().isNotEmpty ||
                key('parts-error').evaluate().isNotEmpty,
            'the parts to be made',
            timeoutMs: 900000);
        if (key('parts-error').evaluate().isNotEmpty) {
          fail('making the parts failed: ${textOf(tester, 'parts-error')}');
        }
        final made = await partsOnDisk(tester, partsDir);
        for (final f in made) {
          log('phone: file "${f.name}" ${f.ms} ms, ${f.width} x ${f.height}, '
              'sound: ${f.sound}');
        }
        log('phone: 3 upright small parts made in '
            '${clock.elapsedMilliseconds} ms');
        expect(made.length, 3);
        for (final (i, f) in made.indexed) {
          expect(f.name, 'Ski day, part ${i + 1} of 3.mp4');
          expect(f.ms, lessThan(60000), reason: f.name);
          expect(f.ms, closeTo(want[i], 150), reason: f.name);
          expect(f.height / f.width, closeTo(16 / 9, 0.02), reason: f.name);
          expect(f.sound, isTrue, reason: f.name);
        }
        // Each part went to the gallery album; the stepper shares one.
        expect(publish.album.length, 3);
        expect(key('parts-share'), findsOneWidget);
        await tester.ensureVisible(key('share-next'));
        await wait(300);
        await shot('9-phone-share');
        log('phone: the stepper says "${textOf(tester, 'share-next-label')}"');
        await tapKey('share-next');
        expect(publish.shares.length, 1);
        expect(publish.shares.single.single, endsWith('part 1 of 3.mp4'));
        log('phone: Next part gave "${p.basename(publish.shares.single.single)}" '
            'to the share sheet; now "${textOf(tester, 'share-next-label')}"');
      });
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
