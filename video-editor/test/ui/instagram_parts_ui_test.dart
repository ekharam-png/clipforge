// "Inspect my video for Instagram" (lib/ui/editor/instagram_parts.dart):
// the proposals, the review of the cuts (play, move, remove, lengths that
// follow), making the numbered parts with a pretend engine, the share
// stepper with a pretend share sheet, and the places the button is in.
// On a phone (390 wide) and on a computer.
import 'dart:io';

import 'package:clipforge/core/model/project.dart';
import 'package:clipforge/core/publish/parts.dart';
import 'package:clipforge/media/media_api.dart';
import 'package:clipforge/ui/app_settings.dart';
import 'package:clipforge/ui/editor/editor_screen.dart';
import 'package:clipforge/ui/editor/export_dialog.dart' show kPartsNoteId;
import 'package:clipforge/ui/editor/instagram_parts.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'fakes.dart';

Finder key(String k) => find.byKey(ValueKey(k));

String textOf(WidgetTester tester, String k) {
  final w = tester.widget(key(k));
  if (w is Text) return w.data!;
  // A line with an icon in front.
  return tester
      .widget<Text>(find.descendant(of: key(k), matching: find.byType(Text)))
      .data!;
}

Future<void> tapKey(WidgetTester tester, String k) async {
  await tester.ensureVisible(key(k));
  await tester.pumpAndSettle();
  await tester.tap(key(k));
  await tester.pumpAndSettle();
}

/// A wide video of [ms] with one clip.
Project video(int ms, {String name = 'Ski day'}) => Project(
      id: 'p1',
      name: name,
      createdAt: DateTime(2026, 11, 1),
      updatedAt: DateTime(2026, 11, 2),
      clips: [
        Clip(
            id: 'a',
            type: ClipType.video,
            path: '/media/talk.mp4',
            sourceDurationMs: ms,
            inMs: 0,
            outMs: ms,
            width: 1920,
            height: 1080),
      ],
      titles: const [
        TitleOverlay(id: 't1', text: 'Welcome', startMs: 1000, endMs: 4000),
      ],
    );

/// Talk of 2.6 s, then a clear pause of 0.5 s, again and again.
TimelineSound talkSound(int ms) => TimelineSound(ms, [
      for (var at = 2600; at + 500 < ms; at += 3100) Pause(at, at + 500),
    ]);

bool inPause(int ms) => ms % 3100 >= 2600 && ms % 3100 <= 3100;

class Harness {
  Harness(this.f);
  final Fakes f;
  final List<(int, int)> played = [];
  int stops = 0;
  int exportWhole = 0;
}

/// The window by itself, on [size], for a video of [ms].
Future<Harness> openPanel(WidgetTester tester, Size size, int ms,
    {TimelineSound? sound, ({int fromMs, int toMs})? range}) async {
  useScreen(tester, size);
  final f = Fakes(projects: const [], missing: const {});
  f.files.desktop = size.width >= 600;
  final dir = Directory.systemTemp.createTempSync('clipforge_ui_parts_');
  addTearDown(() => dir.deleteSync(recursive: true));
  f.publish
    ..folder = dir.path
    ..appFolder = dir.path;
  final h = Harness(f);
  await tester.pumpWidget(f.app(Scaffold(
    body: InstagramPartsPanel(
      project: video(ms),
      engine: f.engine,
      files: f.files,
      publish: f.publish,
      range: range,
      listen: () async => sound ?? talkSound(ms),
      onPlay: (from, to) => h.played.add((from, to)),
      onStopPlay: () => h.stops++,
      onExportWhole: () => h.exportWhole++,
    ),
  )));
  await tester.pumpAndSettle();
  return h;
}

/// Finishes the part the pretend engine is on.
Future<void> finishPart(WidgetTester tester, Fakes f) async {
  final path = f.engine.lastExportPath!;
  File(path).writeAsStringSync('pretend video');
  f.engine.jobs.last.report(0.5);
  await tester.pump();
  f.engine.jobs.last.finish(path);
  await tester.pump();
  await tester.pump();
  await tester.pump();
}

/// Where cut [i] is: Play tells (the played range is around it).
Future<int> cutAt(WidgetTester tester, Harness h, int i) async {
  await tapKey(tester, 'cut-play-$i');
  final (from, to) = h.played.last;
  await tapKey(tester, 'cut-play-$i');
  return (from + to) ~/ 2;
}

void main() {
  setUpAll(loadFonts);

  for (final (label, size) in [('phone', phone), ('desktop', desktop)]) {
    final isPhone = label == 'phone';

    testWidgets('$label: the proposals, with number and lengths', (tester) async {
      final h = await openPanel(tester, size, 200000);
      expect(textOf(tester, 'parts-title'), 'Inspect my video for Instagram');
      expect(find.textContaining('Your video is 3:20 long'), findsOneWidget);
      expect(find.textContaining('Your project is not changed'), findsOneWidget);
      expect(find.text('One-minute parts (recommended)'), findsOneWidget);
      expect(find.text('Longer parts'), findsOneWidget);
      // The cuts are in the pauses, so the lengths are not all the same.
      final lengths = textOf(tester, 'parts-lengths-one_minute');
      expect(lengths, startsWith('4 parts: 0:'));
      expect(textOf(tester, 'parts-lengths-longer'), startsWith('2 parts: '));
      expect(key('parts-unsure-one_minute'), findsNothing);
      expect(key('parts-not-heard'), findsNothing);
      await h.f.screenshot(tester, 'parts_${label}_choose');
      // The first one is chosen: its cuts are what is checked next.
      await tapKey(tester, 'parts-next');
      expect(key('cut-card-2'), findsOneWidget);
      expect(key('cut-card-3'), findsNothing);
      await tapKey(tester, 'parts-back');
      await tapKey(tester, 'parts-choice-longer');
      await tapKey(tester, 'parts-next');
      expect(key('cut-card-0'), findsOneWidget);
      expect(key('cut-card-1'), findsNothing);
      // Longer parts of a wide video: upright is proposed.
      expect(tester.widget<ChoiceChip>(key('parts-shape-upright')).selected, isTrue);
    });

    testWidgets('$label: checking the cuts: play, move, remove; the lengths '
        'follow', (tester) async {
      final h = await openPanel(tester, size, 200000);
      await tapKey(tester, 'parts-next');
      expect(textOf(tester, 'cut-line-0'), endsWith('Clear pause'));
      expect(find.text('Nobody is talking here.'), findsNWidgets(3));
      expect(tester.widget<ChoiceChip>(key('parts-shape-keep')).selected, isTrue);
      expect(textOf(tester, 'parts-names'),
          contains('"Ski day, part 1 of 4.mp4"'));

      // Play: a few seconds around the cut; again stops it.
      await tapKey(tester, 'cut-play-0');
      final (from, to) = h.played.single;
      final cut = from + kCutAuditionMs;
      expect(to - from, 2 * kCutAuditionMs);
      expect(inPause(cut), isTrue, reason: '$cut');
      expect(cut, lessThan(60000));
      expect(find.descendant(of: key('cut-play-0'), matching: find.text('Stop')),
          findsOneWidget);
      await tapKey(tester, 'cut-play-0');
      expect(h.stops, 1);
      expect(find.descendant(of: key('cut-play-0'), matching: find.text('Play')),
          findsOneWidget);
      // Playing ends by itself.
      await tapKey(tester, 'cut-play-1');
      await tester.pump(const Duration(milliseconds: 2 * kCutAuditionMs + 400));
      expect(find.descendant(of: key('cut-play-1'), matching: find.text('Play')),
          findsOneWidget);

      // Half a second later: out of the pause, and both lengths follow.
      final first = textOf(tester, 'part-length-0');
      final second = textOf(tester, 'part-length-1');
      expect(first, partLength(cut));
      await tapKey(tester, 'cut-nudge-0-p500');
      expect(textOf(tester, 'part-length-0'), partLength(cut + 500));
      expect(textOf(tester, 'part-length-1'), isNot(second));
      expect(textOf(tester, 'cut-line-0'), endsWith('No pause found'));
      await tapKey(tester, 'cut-nudge-0-m100');
      expect(textOf(tester, 'part-length-0'), partLength(cut + 400));
      // "Nearest pause" puts it back into one.
      await tapKey(tester, 'cut-to-pause-0');
      expect(textOf(tester, 'cut-line-0'), endsWith('Clear pause'));
      expect(key('cut-to-pause-0'), findsNothing);
      expect(inPause(await cutAt(tester, h, 0)), isTrue);

      // Dragging the strip moves the cut; it lands in the pause near the
      // finger (the strip shows 10 s).
      final before = await cutAt(tester, h, 0);
      await tester.ensureVisible(key('cut-strip-0'));
      await tester.pumpAndSettle();
      final width = tester.getSize(key('cut-strip-0')).width;
      await tester.drag(key('cut-strip-0'), Offset(width * 0.3, 0));
      await tester.pumpAndSettle();
      final after = await cutAt(tester, h, 0);
      expect(after, greaterThan(before + 1500));
      expect(inPause(after), isTrue, reason: '$after');
      expect(textOf(tester, 'cut-line-0'), endsWith('Clear pause'));
      expect(textOf(tester, 'part-length-0'), partLength(after));
      await h.f.screenshot(tester, 'parts_${label}_review');

      // Removing a cut makes one part longer than a minute: asked first.
      await tapKey(tester, 'cut-remove-1');
      expect(find.text('Remove this cut?'), findsOneWidget);
      expect(find.textContaining('longer than a minute'), findsOneWidget);
      await tapKey(tester, 'parts-remove-keep');
      expect(key('cut-card-2'), findsOneWidget);
      await tapKey(tester, 'cut-remove-1');
      await tapKey(tester, 'parts-remove-anyway');
      expect(key('cut-card-2'), findsNothing);
      expect(key('part-length-3'), findsNothing);
      expect(textOf(tester, 'part-note-1'), contains('Longer than a minute'));
      expect(find.text('Make 3 parts'), findsOneWidget);
      expect(textOf(tester, 'parts-names'),
          contains('"Ski day, part 1 of 3.mp4"'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('$label: making the parts: one after another, Cancel, the '
        'files and what comes next', (tester) async {
      final h = await openPanel(tester, size, 200000);
      final f = h.f;
      final dir = f.publish.folder!;
      // A part of an earlier run is never replaced.
      File(p.join(dir, 'Ski day, part 2 of 4.mp4')).writeAsStringSync('old');
      await tapKey(tester, 'parts-next');
      await tapKey(tester, 'parts-size-small');
      await tester.ensureVisible(key('parts-make'));
      await tester.tap(key('parts-make'));
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(f.engine.exports.length, 1);
      expect(textOf(tester, 'parts-progress-label'), contains('Part 1 of 4'));
      expect(key('parts-close-x'), findsNothing);
      // Cancel: back to the cuts, nothing lost.
      await tester.tap(key('parts-cancel'));
      await tester.pumpAndSettle();
      expect(f.engine.jobs.single.cancelled, isTrue);
      expect(textOf(tester, 'parts-note'), contains('No part was made'));
      expect(key('cut-card-2'), findsOneWidget);

      await tester.ensureVisible(key('parts-make'));
      await tester.tap(key('parts-make'));
      await tester.pump();
      await tester.pump();
      await tester.pump();
      var sum = 0;
      for (var i = 0; i < 4; i++) {
        expect(f.engine.exports.length, i + 2);
        final x = f.engine.exports.last;
        expect(p.basename(x.path), 'Ski day (2), part ${i + 1} of 4.part.mp4');
        expect(x.project.durationMs, lessThan(60000));
        expect(x.options.quality, ExportQuality.small);
        // The title of the first seconds is in part 1 only.
        expect(x.project.titles.length, i == 0 ? 1 : 0);
        sum += x.project.durationMs;
        expect(textOf(tester, 'parts-progress-label'),
            contains('Part ${i + 1} of 4'));
        await finishPart(tester, f);
      }
      expect(sum, 200000);
      await tester.pumpAndSettle();
      expect(textOf(tester, 'parts-done'), '4 parts are ready');
      for (var i = 0; i < 4; i++) {
        expect(textOf(tester, 'parts-file-$i'),
            'Ski day (2), part ${i + 1} of 4.mp4');
        expect(File(p.join(dir, 'Ski day (2), part ${i + 1} of 4.mp4')).existsSync(),
            isTrue);
      }
      expect(File(p.join(dir, 'Ski day, part 2 of 4.mp4')).readAsStringSync(), 'old');
      expect(Directory(dir).listSync().where((e) => e.path.endsWith('.txt')), isEmpty);
      expect(find.textContaining('Your project is as it was'), findsOneWidget);
      if (isPhone) {
        expect(f.publish.albumSaves.map((s) => (p.basename(s.path), s.album)), [
          for (var i = 1; i <= 4; i++) ('Ski day (2), part $i of 4.mp4', 'Ski day'),
        ]);
        expect(key('parts-share'), findsOneWidget);
        expect(key('parts-folder'), findsNothing);
      } else {
        expect(key('parts-share'), findsNothing);
        await tapKey(tester, 'parts-folder');
        expect(p.basename(f.publish.shown.single), 'Ski day (2), part 1 of 4.mp4');
        await tapKey(tester, 'parts-open-instagram');
        expect(f.publish.opened.single, contains('instagram.com'));
      }
      await f.screenshot(tester, 'parts_${label}_done');
      expect(tester.takeException(), isNull);
    });

    testWidgets('$label: a short video already fits in one part', (tester) async {
      final h = await openPanel(tester, size, 40000);
      expect(textOf(tester, 'parts-fits'), 'This video already fits in one part');
      expect(find.textContaining('is 0:40 long, under a minute'), findsOneWidget);
      expect(key('parts-next'), findsNothing);
      await tapKey(tester, 'parts-export-whole');
      expect(h.exportWhole, 1);
    });

    testWidgets('$label: no pauses, a selected part, sound that cannot be '
        'heard', (tester) async {
      // Two minutes of non-stop sound: the cut is said to be unsure.
      var h = await openPanel(tester, size, 120000,
          sound: TimelineSound(120000, const []));
      expect(textOf(tester, 'parts-unsure-one_minute'),
          '2 of 2 cuts are not in a clear pause.');
      expect(key('parts-choice-longer'), findsNothing);
      await tapKey(tester, 'parts-next');
      expect(textOf(tester, 'cut-line-0'), endsWith('No pause found'));
      expect(textOf(tester, 'part-note-0'), isNotEmpty);
      await tapKey(tester, 'cut-to-pause-0');
      expect(textOf(tester, 'parts-note'), 'There is no pause near this cut.');
      expect(h.stops, 0);

      // Only the selected part of the timeline.
      await tester.pumpWidget(const SizedBox());
      h = await openPanel(tester, size, 200000,
          range: (fromMs: 20000, toMs: 110000));
      expect(find.textContaining('The selected part is 1:30 long'), findsOneWidget);
      expect(textOf(tester, 'parts-range-note'), contains('0:20.0 to 1:50.0'));
      await tapKey(tester, 'parts-next');
      final cut = await cutAt(tester, h, 0);
      expect(cut, inExclusiveRange(20000, 110000));
      expect(textOf(tester, 'part-length-0'), partLength(cut - 20000));

      await tester.pumpWidget(const SizedBox());
      await openPanel(tester, size, 120000,
          sound: TimelineSound(120000, const [], heard: false));
      expect(key('parts-not-heard'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  group('sharing the parts (a pretend share sheet)', () {
    Future<Fakes> openStepper(WidgetTester tester, int count) async {
      useScreen(tester, phone);
      final f = Fakes(projects: const [], missing: const {});
      f.files.desktop = false;
      await tester.pumpWidget(f.app(Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: PartsShareStepper(paths: [
            for (var i = 1; i <= count; i++) '/out/Ski day, part $i of $count.mp4',
          ], publish: f.publish),
        ),
      )));
      await tester.pumpAndSettle();
      return f;
    }

    testWidgets('Next part goes one at a time and says which is next; Back '
        'goes back', (tester) async {
      final f = await openStepper(tester, 3);
      expect(textOf(tester, 'share-next-label'), 'Next: Part 1 of 3');
      expect(textOf(tester, 'share-next-file'), 'Ski day, part 1 of 3.mp4');
      expect(find.text('Share part 1'), findsOneWidget);
      expect(tester.widget<OutlinedButton>(key('share-back')).onPressed, isNull);
      await tapKey(tester, 'share-next');
      expect(f.publish.shares.single.paths, ['/out/Ski day, part 1 of 3.mp4']);
      expect(textOf(tester, 'share-next-label'), 'Next: Part 2 of 3');
      expect(find.text('Next part (2 of 3)'), findsOneWidget);
      await tapKey(tester, 'share-next');
      expect(f.publish.shares.last.paths, ['/out/Ski day, part 2 of 3.mp4']);
      expect(textOf(tester, 'share-next-label'), 'Next: Part 3 of 3');
      // Back: part 2 again (the post did not go through).
      await tapKey(tester, 'share-back');
      expect(textOf(tester, 'share-next-label'), 'Next: Part 2 of 3');
      await tapKey(tester, 'share-next');
      expect(f.publish.shares.last.paths, ['/out/Ski day, part 2 of 3.mp4']);
      await tapKey(tester, 'share-next');
      expect(f.publish.shares.last.paths, ['/out/Ski day, part 3 of 3.mp4']);
      expect(f.publish.shares.length, 4);
      expect(f.publish.shares.every((s) => s.paths.length == 1), isTrue);
      expect(textOf(tester, 'share-next-label'), 'All 3 parts were shared');
      expect(key('share-next'), findsNothing);
      await tapKey(tester, 'share-again');
      expect(textOf(tester, 'share-next-label'), 'Next: Part 1 of 3');
      expect(tester.takeException(), isNull);
    });

    testWidgets('Share all hands every part to the share sheet at once, and '
        'says what is not known about Instagram', (tester) async {
      final f = await openStepper(tester, 3);
      expect(textOf(tester, 'share-all-note'),
          allOf(contains('WhatsApp'), contains('has not been tried')));
      expect(find.text('Share all 3 parts'), findsOneWidget);
      await tapKey(tester, 'share-all');
      expect(f.publish.shares.single.paths, [
        '/out/Ski day, part 1 of 3.mp4',
        '/out/Ski day, part 2 of 3.mp4',
        '/out/Ski day, part 3 of 3.mp4',
      ]);
      // Sharing all does not move "Next part".
      expect(textOf(tester, 'share-next-label'), 'Next: Part 1 of 3');
    });

    testWidgets('one file: just Share', (tester) async {
      final f = await openStepper(tester, 1);
      expect(key('parts-share'), findsNothing);
      await tapKey(tester, 'share-all');
      expect(f.publish.shares.single.paths.length, 1);
    });
  });

  group('where the button is', () {
    Future<Fakes> open(WidgetTester tester, Size size, Project project,
        {bool menuBar = false, bool suggestions = false}) async {
      useScreen(tester, size);
      final f = Fakes(projects: [project], missing: const {});
      f.files.desktop = size.width >= 600;
      if (suggestions) f.prefs.flags.remove(kSuggestionsOffFlag);
      await tester.pumpWidget(
          f.app(const EditorScreen(projectId: 'p1'), menuBar: menuBar));
      await tester.pumpAndSettle();
      return f;
    }

    Future<void> openExport(WidgetTester tester) async {
      await tester.tap(find.widgetWithText(FilledButton, 'Export'));
      await tester.pumpAndSettle();
    }

    testWidgets('computer: File > Inspect for Instagram…', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final f = await open(tester, desktop, video(95000), menuBar: true);
      await tester.tap(find.text('File'));
      await tester.pumpAndSettle();
      expect(find.text('Inspect for Instagram…'), findsOneWidget);
      await tester.tap(key('menu-inspect-instagram'));
      await tester.pumpAndSettle();
      expect(textOf(tester, 'parts-title'), 'Inspect my video for Instagram');
      // The pretend engine cannot listen: equal parts, said so.
      expect(key('parts-not-heard'), findsOneWidget);
      expect(textOf(tester, 'parts-lengths-one_minute'), '2 parts: 0:47.5, 0:47.5');
      await tapKey(tester, 'parts-next');
      // Play goes to the timeline's player.
      await tapKey(tester, 'cut-play-0');
      await tapKey(tester, 'cut-play-0');
      await tapKey(tester, 'parts-close-x');
      expect(key('parts-title'), findsNothing);
      // Nothing was changed: no step in History, nothing saved anew.
      expect(f.store.projects.values.single.clips.single.outMs, 95000);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('phone: More > Inspect my video for Instagram', (tester) async {
      await open(tester, phone, video(95000));
      await tapMore(tester, 'more-inspectInstagram');
      expect(textOf(tester, 'parts-title'), 'Inspect my video for Instagram');
      expect(key('parts-choice-one_minute'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    for (final (label, size) in [('phone', phone), ('desktop', desktop)]) {
      testWidgets('$label: the Export window, next to the Instagram '
          'destination', (tester) async {
        await open(tester, size, video(95000));
        await openExport(tester);
        expect(key('export-inspect-instagram'), findsNothing);
        await tapKey(tester, 'export-dest-instagram');
        expect(find.text('Inspect my video for Instagram'), findsOneWidget);
        // Suggestions are off here: the button, without the line.
        expect(key('export-parts-note'), findsNothing);
        await tapKey(tester, 'export-inspect-instagram');
        expect(find.text('Where is it going?'), findsNothing);
        expect(textOf(tester, 'parts-title'), 'Inspect my video for Instagram');
        expect(tester.takeException(), isNull);
      });

      testWidgets('$label: longer than a minute and going to Instagram: a '
          'suggestion that can be closed and turned off', (tester) async {
        var f = await open(tester, size, video(95000), suggestions: true);
        await openExport(tester);
        expect(key('export-parts-note'), findsNothing);
        await tapKey(tester, 'export-dest-instagram');
        expect(key('export-parts-note'), findsOneWidget);
        expect(find.textContaining('This video is 1:35 long'), findsOneWidget);
        await f.screenshot(tester, 'parts_${label}_export_note');
        // Close: gone for this project, the button stays.
        await tapKey(tester, 'export-parts-note-close');
        expect(key('export-parts-note'), findsNothing);
        expect(key('export-inspect-instagram'), findsOneWidget);
        expect(f.prefs.flags, contains(hintProjectFlag(kPartsNoteId, 'p1')));
        expect(f.prefs.flags, isNot(contains(hintOffFlag(kPartsNoteId))));

        // Another run: "Don't show again" turns it off everywhere.
        await tester.pumpWidget(const SizedBox());
        f = await open(tester, size, video(95000), suggestions: true);
        await openExport(tester);
        await tapKey(tester, 'export-dest-instagram');
        await tapKey(tester, 'export-parts-note-never');
        expect(key('export-parts-note'), findsNothing);
        expect(f.prefs.flags, contains(hintOffFlag(kPartsNoteId)));
        expect(await AppSettings(f.prefs).hiddenHints(), contains(kPartsNoteId));
        expect(key('export-inspect-instagram'), findsOneWidget);

        // The line itself opens the window.
        await tester.pumpWidget(const SizedBox());
        f = await open(tester, size, video(95000), suggestions: true);
        await openExport(tester);
        await tapKey(tester, 'export-dest-instagram');
        await tapKey(tester, 'export-inspect-instagram');
        expect(textOf(tester, 'parts-title'), 'Inspect my video for Instagram');

        // A video that fits: no line.
        await tester.pumpWidget(const SizedBox());
        f = await open(tester, size, video(40000), suggestions: true);
        await openExport(tester);
        await tapKey(tester, 'export-dest-instagram');
        expect(key('export-parts-note'), findsNothing);
        expect(key('export-inspect-instagram'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
