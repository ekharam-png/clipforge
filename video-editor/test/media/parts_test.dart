// "Inspect my video for Instagram": the pauses of the TIMELINE from the
// sound pictures of the files (pure), the names of the parts, and - with
// the real ffmpeg - talk-like sound with known pauses inspected, cut into
// parts and exported.

import 'dart:io';

import 'package:clipforge/core/editor/project_editor.dart';
import 'package:clipforge/core/model/project.dart';
import 'package:clipforge/core/publish/parts.dart';
import 'package:clipforge/media/export_kit.dart';
import 'package:clipforge/media/media_api.dart';
import 'package:clipforge/media/parts_export.dart';
import 'package:clipforge/media/sound_peaks.dart';
import 'package:clipforge/media/timeline_sound.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support.dart';

/// Talk at [talkDb] with a pause ([pauseDb]) of [pauseMs] at the end of
/// every [everyMs].
SoundPeaks talking(int ms,
    {int everyMs = 3000,
    int pauseMs = 500,
    double talkDb = -18,
    double pauseDb = -55}) {
  final db = <double>[
    for (var t = 0; t < ms; t += kPeakHopMs)
      (t % everyMs) >= everyMs - pauseMs ? pauseDb : talkDb,
  ];
  return SoundPeaks.fromLevels(db);
}

Clip video(String id, String path, int ms,
        {int inMs = 0, int? outMs, double speed = 1, bool muted = false}) =>
    Clip(
        id: id,
        type: ClipType.video,
        path: path,
        sourceDurationMs: ms,
        inMs: inMs,
        outMs: outMs ?? ms,
        width: 1920,
        height: 1080,
        speed: speed,
        muted: muted);

Project project(List<Clip> clips,
        {List<AudioClip> audio = const [],
        List<SoundTrack> tracks = const [],
        String name = 'Ski day'}) =>
    Project(
        id: 'p',
        name: name,
        createdAt: t0,
        updatedAt: t0,
        clips: clips,
        audio: audio,
        tracks: tracks);

void main() {
  group('the pauses of the timeline', () {
    test('a video: its own pauses, through trim and speed', () {
      final peaks = talking(120000);
      // From 10 s of the file, at double speed: the pause at 11.5-12 s of
      // the file is at 0.75-1 s of the timeline.
      final p0 = project([video('a', 'a.mp4', 120000, inMs: 10000, speed: 2)]);
      final s = timelineSoundOf(p0, (_, _) => peaks);
      expect(s.totalMs, 55000);
      expect(s.heard, isTrue);
      expect(s.pauses.first.startMs, closeTo(750, 21));
      expect(s.pauses.first.endMs, closeTo(1000, 21));
      // The speech rule works in FILE time (500 ms pauses), so they are
      // found; on the timeline they are 250 ms: short, so weak.
      expect(s.pauses.every((x) => !x.clear), isTrue);
      final plain = timelineSoundOf(
          project([video('a', 'a.mp4', 120000)]), (_, _) => peaks);
      expect(plain.pauses.length, 40);
      expect(plain.pauses.first.startMs, 2500);
      expect(plain.pauses.first.endMs, 3000);
      expect(plain.pauses.every((x) => x.clear), isTrue);
      // The level curve: talk above the line, the pauses far below.
      expect(plain.levels![1000 ~/ 20], greaterThan(0));
      expect(plain.levels![2700 ~/ 20], lessThan(-100));
    });

    test('two clips: each mapped to its place', () {
      final a = talking(60000), b = talking(60000, everyMs: 4000);
      final s = timelineSoundOf(
          project([video('a', 'a.mp4', 60000), video('b', 'b.mp4', 60000)]),
          (path, _) => path == 'a.mp4' ? a : b);
      expect(s.totalMs, 120000);
      expect(s.pauseAt(2750), isNotNull);
      expect(s.pauseAt(60000 + 3750), isNotNull);
      expect(s.pauseAt(60000 + 2750), isNull);
    });

    test('music on its own row is left out, however loud', () {
      final talk = talking(120000);
      final music = SoundPeaks.fromLevels(List.filled(6000, -10.0));
      final p0 = project([
        video('a', 'a.mp4', 120000)
      ], audio: const [
        AudioClip(
            id: 'm',
            path: 'm.mp3',
            sourceDurationMs: 120000,
            startMs: 0,
            inMs: 0,
            outMs: 120000),
      ]);
      expect([for (final w in timelineSoundsOf(p0)) w.path], ['a.mp4']);
      final s = timelineSoundOf(p0, (path, _) => path == 'a.mp4' ? talk : music);
      expect(s.pauses.length, 40);
      expect(s.pauses.every((x) => x.clear), isTrue);
    });

    test('music INSIDE the recording: the pauses are weak', () {
      // Talk at -18 dB over music at -27 dB: 9 dB apart.
      final peaks = talking(120000, pauseDb: -27);
      final s = timelineSoundOf(
          project([video('a', 'a.mp4', 120000)]), (_, _) => peaks);
      expect(s.pauses.length, 40);
      expect(s.pauses.every((x) => !x.clear), isTrue);
      final one = inspectParts(s).proposal(PartsKind.oneMinute)!;
      expect(one.cuts, isNotEmpty);
      for (final c in one.cuts) {
        expect(c.confidence, CutConfidence.weak);
        expect(c.ms % 3000, inInclusiveRange(2600, 2900));
      }
    });

    test('steady loud sound: no pause, the quietest moment', () {
      final db = List<double>.filled(6000, -20.0);
      // One small dip at 41 s (less than a dB: not a pause).
      for (var i = 41000 ~/ 20; i < 41400 ~/ 20; i++) {
        db[i] = -20.6;
      }
      final s = timelineSoundOf(project([video('a', 'a.mp4', 120000)]),
          (_, _) => SoundPeaks.fromLevels(db));
      expect(s.pauses, isEmpty);
      final cut = inspectParts(s).proposal(PartsKind.oneMinute)!.cuts.first;
      expect(cut.confidence, CutConfidence.none);
      expect(cut.ms, inInclusiveRange(41000, 41400));
    });

    test('a voice row is listened to; the muted camera sound is not', () {
      final voice = talking(120000, everyMs: 5000);
      final camera = SoundPeaks.fromLevels(List.filled(6000, -20.0));
      final p0 = project([
        video('a', 'a.mp4', 120000, muted: true)
      ], audio: const [
        AudioClip(
            id: 'v',
            path: 'v.wav',
            sourceDurationMs: 120000,
            startMs: 0,
            inMs: 0,
            outMs: 120000,
            trackId: 'voice'),
      ], tracks: const [
        SoundTrack(id: 'voice', name: 'Voice', speech: true),
      ]);
      expect([for (final w in timelineSoundsOf(p0)) w.path], ['v.wav']);
      final s =
          timelineSoundOf(p0, (path, _) => path == 'v.wav' ? voice : camera);
      expect(s.pauses.length, 24);
      expect(s.pauseAt(4750), isNotNull);
    });

    test('a silenced part of the timeline is a pause', () {
      final peaks = SoundPeaks.fromLevels([
        for (var t = 0; t < 120000; t += 20) t % 700 < 500 ? -18.0 : -50.0,
      ]);
      // Gaps of 200 ms only: no pause by itself.
      final clip = video('a', 'a.mp4', 120000);
      expect(
          timelineSoundOf(project([clip]), (_, _) => peaks).pauses, isEmpty);
      final silenced = project(
          [clip.copyWith(quiet: const [QuietRange(50000, 52000)])]);
      final s = timelineSoundOf(silenced, (_, _) => peaks);
      expect(s.pauses.length, 1);
      expect(s.pauses.single.startMs, lessThanOrEqualTo(50020));
      expect(s.pauses.single.endMs, greaterThanOrEqualTo(51980));
    });

    test('no sound at all is one long pause; unreadable sound is not heard',
        () {
      final quiet = Clip(
          id: 'a',
          type: ClipType.video,
          path: 'a.mp4',
          sourceDurationMs: 90000,
          inMs: 0,
          outMs: 90000,
          width: 1920,
          height: 1080,
          hasAudio: false);
      final s = timelineSoundOf(project([quiet]), (_, _) => null);
      expect(s.heard, isTrue);
      expect(s.pauses.single.lengthMs, 90000);
      expect(inspectParts(s).proposals.first.unsureCuts, 0);
      final gone =
          timelineSoundOf(project([video('a', 'a.mp4', 90000)]), (_, _) => null);
      expect(gone.heard, isFalse);
      expect(inspectParts(gone).proposals.first.cuts.single.confidence,
          CutConfidence.none);
    });

    test('photos with music: the music is listened to', () {
      final photo = Clip(
          id: 'a',
          type: ClipType.photo,
          path: 'a.jpg',
          sourceDurationMs: 0,
          inMs: 0,
          outMs: 60000,
          width: 1920,
          height: 1080,
          hasAudio: false);
      final p0 = project([
        photo,
        photo.copyWith(id: 'b')
      ], audio: const [
        AudioClip(
            id: 'm',
            path: 'm.mp3',
            sourceDurationMs: 120000,
            startMs: 0,
            inMs: 0,
            outMs: 120000),
      ]);
      expect([for (final w in timelineSoundsOf(p0)) w.path], ['m.mp3']);
      final s = timelineSoundOf(p0, (_, _) => talking(120000));
      expect(s.pauses, isNotEmpty);
    });
  });

  group('names and shapes', () {
    test('"Ski day, part 1 of 4.mp4", safe for a file system', () {
      expect(partFileNames('Ski day', 4), [
        'Ski day, part 1 of 4.mp4',
        'Ski day, part 2 of 4.mp4',
        'Ski day, part 3 of 4.mp4',
        'Ski day, part 4 of 4.mp4',
      ]);
      expect(partFileNames('What? A/B: "test"', 2).first,
          'What_ A_B_ _test_, part 1 of 2.mp4');
      expect(partFileNames('  ', 2).first, 'Video, part 1 of 2.mp4');
      expect(partFileNames('Ski day', 1), ['Ski day.mp4']);
    });

    test('existing files are never overwritten: the whole set moves on', () {
      final dir = Directory.systemTemp.createTempSync('clipforge_parts_');
      addTearDown(() => dir.deleteSync(recursive: true));
      expect(freePartFileNames(dir.path, 'Ski day', 2).first,
          'Ski day, part 1 of 2.mp4');
      File(p.join(dir.path, 'Ski day, part 2 of 2.mp4')).writeAsStringSync('x');
      expect(freePartFileNames(dir.path, 'Ski day', 2),
          ['Ski day (2), part 1 of 2.mp4', 'Ski day (2), part 2 of 2.mp4']);
      // Another number of parts does not clash.
      expect(freePartFileNames(dir.path, 'Ski day', 3).first,
          'Ski day, part 1 of 3.mp4');
      // A half-made file of an export that is still running counts.
      File(p.join(dir.path, 'Ski day (2), part 1 of 2.part.mp4'))
          .writeAsStringSync('x');
      expect(freePartFileNames(dir.path, 'Ski day', 2).first,
          'Ski day (3), part 1 of 2.mp4');
    });

    test('the shape that is suggested, and the presets', () {
      final wide = project([video('a', 'a.mp4', 200000)]);
      expect(suggestedPartsShape(wide, PartsKind.oneMinute), PartsShape.keep);
      expect(suggestedPartsShape(wide, PartsKind.natural), PartsShape.keep);
      expect(suggestedPartsShape(wide, PartsKind.longer), PartsShape.upright);
      final tall = ProjectEditor(wide)..setAspect(CanvasAspect.portrait9x16);
      expect(alreadyUpright(tall.project), isTrue);
      expect(
          suggestedPartsShape(tall.project, PartsKind.longer), PartsShape.keep);
      expect(partsChoice(PartsShape.keep, PartsSize.full).destination.id,
          'instagram');
      expect(partsChoice(PartsShape.upright, PartsSize.full).destination.id,
          'shorts');
      expect(partsChoice(PartsShape.keep, PartsSize.small).destination.quality,
          ExportQuality.small);
      // Keep the shape: the same shape at 1080p; upright: 9:16, blurred.
      final keep = partsVariant(wide, PartsShape.keep, PartsSize.full);
      expect((keep.canvasSize.width, keep.canvasSize.height), (1920, 1080));
      final up = partsVariant(wide, PartsShape.upright, PartsSize.full);
      expect((up.canvasSize.width, up.canvasSize.height), (1080, 1920));
      expect(up.clips.single.fit, FitMode.blur);
      expect(wide.clips.single.fit, FitMode.fit, reason: 'untouched');
    });

    test('the plan: ranges of the project, which stays as it was', () async {
      final wide = project([
        video('a', 'a.mp4', 100000),
        video('b', 'b.mp4', 100000),
      ]).copyWith(titles: const [
        TitleOverlay(id: 't1', text: 'Inside part 1', startMs: 5000, endMs: 9000),
        TitleOverlay(id: 't2', text: 'Over the cut', startMs: 48000, endMs: 53000),
        TitleOverlay(id: 't3', text: 'Late', startMs: 150000, endMs: 155000),
      ]);
      final before = wide.toJson().toString();
      final bounds = [0, 50000, 100000, 150000, 200000];
      final plan = await planParts(wide, bounds,
          fileNames: partFileNames(wide.name, 4), useHardwareEncoder: false);
      expect(wide.toJson().toString(), before);
      expect(plan.items.length, 4);
      expect([for (final i in plan.items) i.project.durationMs],
          [50000, 50000, 50000, 50000]);
      expect([for (final i in plan.items) i.label],
          ['Part 1 of 4', 'Part 2 of 4', 'Part 3 of 4', 'Part 4 of 4']);
      expect(plan.items[1].fileName, 'Ski day, part 2 of 4.mp4');
      List<String> texts(int i) =>
          [for (final t in plan.items[i].project.titles) t.text];
      // A title inside a part stays; one that spans a cut is in both.
      expect(texts(0), ['Inside part 1', 'Over the cut']);
      expect(texts(1), ['Over the cut']);
      expect(texts(2), isEmpty);
      expect(texts(3), ['Late']);
      final over0 = plan.items[0].project.titles.last;
      expect((over0.startMs, over0.endMs), (48000, 50000));
      final over1 = plan.items[1].project.titles.single;
      expect((over1.startMs, over1.endMs), (0, 3000));
      final late = plan.items[3].project.titles.single;
      expect((late.startMs, late.endMs), (0, 5000));
    });
  });

  group('with the real ffmpeg', () {
    if (!ffmpegOk) {
      test('needs ffmpeg', () {}, skip: 'ffmpeg not found');
      return;
    }
    setUpAll(() {
      setUpMedia();
      const x264 = ['-c:v', 'libx264', '-preset', 'ultrafast', '-pix_fmt', 'yuv420p'];
      // "Talk": a 220 Hz tone for 2.6 s, then 0.5 s of nothing, over a
      // faint hiss; 130 s. One longer pause from 21.2 s to 24.8 s.
      const talk = "0.4*sin(2*PI*220*t)*lt(mod(t,3.1),2.6)*(1-between(t,21.7,24.8))"
          "+0.002*sin(2*PI*1370*t)";
      ff([
        '-f', 'lavfi', '-i', 'testsrc2=s=320x180:r=30:d=130',
        '-f', 'lavfi', '-i', "aevalsrc='$talk':s=44100:d=130",
        ...x264, '-c:a', 'aac', '-b:a', '96k', '-shortest', f('talk.mp4'),
      ]);
      // The same talk with constant "music" in the recording: 8 dB under.
      const music = "0.4*sin(2*PI*220*t)*lt(mod(t,3.1),2.6)"
          "+0.11*sin(2*PI*330*t)+0.05*sin(2*PI*495*t)";
      ff([
        '-f', 'lavfi', '-i', 'testsrc2=s=320x180:r=30:d=75',
        '-f', 'lavfi', '-i', "aevalsrc='$music':s=44100:d=75",
        ...x264, '-c:a', 'aac', '-b:a', '96k', '-shortest', f('talkmusic.mp4'),
      ]);
    });
    tearDownAll(tearDownMedia);

    Clip real(String file, int ms) => Clip(
        id: file,
        type: ClipType.video,
        path: f(file),
        sourceDurationMs: ms,
        inMs: 0,
        outMs: ms,
        width: 320,
        height: 180);

    /// Inspects, plans and exports; returns the files in part order.
    Future<List<Probe>> make(Project long, PartsProposal proposal, String folder,
        {PartsShape shape = PartsShape.keep,
        PartsSize size = PartsSize.small}) async {
      final names = freePartFileNames(folder, long.name, proposal.count);
      final plan = await planParts(long, proposal.bounds,
          shape: shape, size: size, fileNames: names, useHardwareEncoder: false);
      final run = runExportKit(engine, plan, folder, writeText: false);
      final labels = <String>{};
      run.progress.listen((pr) => labels.add('${pr.index + 1} of ${pr.count}'));
      final result = await run.done;
      expect(result.textPath, isNull);
      expect(labels.length, proposal.count);
      expect([for (final x in result.files) p.basename(x.path)], names);
      return [for (final n in names) ffprobe(p.join(folder, n))];
    }

    test('talk with known pauses: inspected, cut in the pauses, exported',
        () async {
      final long = project([real('talk.mp4', 130000)]);
      final sound = await listenToTimeline(long, engine, cacheDir: f('peaks'));
      expect(sound.heard, isTrue);
      // Every pause of the fixture is found (42 of 0.5 s, one of them
      // inside the long one), give or take the hop.
      expect(sound.pauses.length, inInclusiveRange(39, 42));
      for (final x in sound.pauses) {
        // (The very end of the file is a pause cut short.)
        if (x.endMs >= sound.totalMs - 40) continue;
        expect(x.clear, isTrue, reason: '$x');
        if (x.lengthMs > 1000) {
          expect(x.startMs, closeTo(21200, 120));
          expect(x.endMs, closeTo(24800, 120));
          continue;
        }
        expect(x.startMs % 3100, closeTo(2600, 80), reason: '$x');
        expect(x.lengthMs, closeTo(500, 80), reason: '$x');
      }
      final found = inspectParts(sound);
      expect(found.fitsInOne, isFalse);
      expect([for (final x in found.proposals) x.kind],
          [PartsKind.oneMinute, PartsKind.natural]);
      final one = found.proposal(PartsKind.oneMinute)!;
      expect(one.count, 3);
      for (final c in one.cuts) {
        expect(c.confidence, CutConfidence.clear);
        expect(c.ms % 3100, inInclusiveRange(2650, 3050),
            reason: 'cut ${c.ms} is inside a pause of the fixture');
      }
      // The natural breaks use the long pause.
      final natural = found.proposal(PartsKind.natural)!;
      expect([for (final c in natural.cuts) c.ms],
          contains(inInclusiveRange(21300, 24700)));

      final folder = f('parts');
      final files = await make(long, one, folder);
      expect(files.length, 3);
      expect(Directory(folder).listSync().map((e) => p.basename(e.path)).toSet(), {
        'Ski day, part 1 of 3.mp4',
        'Ski day, part 2 of 3.mp4',
        'Ski day, part 3 of 3.mp4',
      });
      var sum = 0;
      for (var i = 0; i < files.length; i++) {
        final ms = files[i].streamMs('video');
        expect(ms, lessThan(60000));
        expect(files[i].durationMs, lessThan(60000));
        expect(ms, closeTo(one.lengths[i], 40), reason: 'part ${i + 1}');
        // The small preset keeps the video's own shape (and never makes
        // a small video bigger).
        expect((files[i].width, files[i].height), (320, 180));
        sum += ms;
      }
      expect(sum, closeTo(130000, 60), reason: 'the parts add up');
      // No part starts or ends in the tone: 100 ms at each cut are quiet.
      for (var i = 0; i < files.length; i++) {
        final path = p.join(folder, 'Ski day, part ${i + 1} of 3.mp4');
        final len = one.lengths[i];
        if (i > 0) {
          expect(meanVolume(path, fromMs: 0, toMs: 100), lessThan(-40));
        }
        if (i < files.length - 1) {
          expect(meanVolume(path, fromMs: len - 120, toMs: len - 20),
              lessThan(-40));
        }
        // And there is talk in between.
        expect(meanVolume(path, fromMs: 1000, toMs: 2000), greaterThan(-20));
      }

      // Again into the same folder: nothing is overwritten.
      final first = File(p.join(folder, 'Ski day, part 1 of 3.mp4'));
      final stamp = first.lastModifiedSync();
      final size = first.lengthSync();
      final two = PartsDraft.fromTimes(sound, [one.cuts.first.ms]).proposal;
      final again = freePartFileNames(folder, long.name, 3);
      expect(again.first, 'Ski day (2), part 1 of 3.mp4');
      expect(freePartFileNames(folder, long.name, two.count),
          ['Ski day, part 1 of 2.mp4', 'Ski day, part 2 of 2.mp4']);
      expect(first.lastModifiedSync(), stamp);
      expect(first.lengthSync(), size);
    }, timeout: const Timeout(Duration(minutes: 8)));

    test('constant music in the recording: weak pauses, still cut in them, '
        'upright with blurred sides', () async {
      final long = project([real('talkmusic.mp4', 75000)], name: 'Band night');
      final sound = await listenToTimeline(long, engine, cacheDir: f('peaks'));
      expect(sound.pauses.length, greaterThan(15));
      expect(sound.pauses.where((x) => x.clear), isEmpty,
          reason: 'the music fills the pauses: none is clear');
      final found = inspectParts(sound);
      final one = found.proposal(PartsKind.oneMinute)!;
      expect(one.count, 2);
      final cut = one.cuts.single;
      expect(cut.confidence, CutConfidence.weak);
      expect(cut.ms % 3100, inInclusiveRange(2620, 3080),
          reason: 'cut ${cut.ms} is inside a pause of the talk');
      final folder = f('parts music');
      final files = await make(long, one, folder,
          shape: PartsShape.upright, size: PartsSize.full);
      expect(files.length, 2);
      var sum = 0;
      for (var i = 0; i < 2; i++) {
        expect((files[i].width, files[i].height), (1080, 1920));
        expect(files[i].durationMs, lessThan(60000));
        sum += files[i].streamMs('video');
      }
      expect(sum, closeTo(75000, 40));
      expect(File(p.join(folder, 'Band night, part 2 of 2.mp4')).existsSync(),
          isTrue);
      // Blurred sides, not black bars: the top of the upright frame.
      final top = frameAt(
          p.join(folder, 'Band night, part 1 of 2.mp4'), 1000, 1080, 1920);
      expect(top.luma(x0: 300, y0: 100, x1: 780, y1: 300), greaterThan(30));
    }, timeout: const Timeout(Duration(minutes: 8)));
  });
}
