// "Inspect for Instagram" in the Claude tools: inspect_for_instagram (the
// real ffmpeg reads the sound of a made-up talk with known pauses) and
// export_parts as ONE background job (an engine that only pretends, and
// remembers what it was asked to render) that get_export_status and
// cancel_export cover.
import 'dart:async';
import 'dart:io';

import 'package:clipforge/core/model/project.dart';
import 'package:clipforge/mcp/export_jobs.dart';
import 'package:clipforge/media/media_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support.dart';

/// Writes a small file per export and remembers the project of each.
class RecordingEngine implements MediaEngine {
  final List<({Project project, String path, ExportOptions options})> exports = [];
  Completer<void>? gate;

  @override
  ExportJob export(Project project, String outputPath,
      {ExportOptions options = const ExportOptions()}) {
    exports.add((project: project, path: outputPath, options: options));
    return _Job(this, outputPath, project.durationMs).._run();
  }

  final Map<String, int> _lengths = {};

  @override
  Future<MediaInfo> probe(String path) async => MediaInfo(
      durationMs: _lengths[p.basename(path)] ?? 0,
      width: 1920,
      height: 1080,
      hasVideo: true,
      hasAudio: true);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('$invocation');
}

class _Job implements ExportJob {
  _Job(this.engine, this.path, this.ms);
  final RecordingEngine engine;
  final String path;
  final int ms;
  final _progress = StreamController<ExportProgress>.broadcast();
  final _done = Completer<String>();
  bool _cancelled = false;

  Future<void> _run() async {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    _progress.add(const ExportProgress(0.5));
    if (engine.gate != null) await engine.gate!.future;
    await Future<void>.delayed(const Duration(milliseconds: 5));
    if (_cancelled) {
      _done.completeError(ExportException('Export cancelled', cancelled: true));
      return;
    }
    File(path).writeAsStringSync('pretend video');
    // The runner renames "<name>.part.mp4" to "<name>.mp4".
    engine._lengths[p.basename(path).replaceFirst('.part.', '.')] = ms;
    _done.complete(path);
  }

  @override
  Stream<ExportProgress> get progress => _progress.stream;
  @override
  Future<String> get done => _done.future;
  @override
  Future<void> cancel() async => _cancelled = true;
  @override
  VideoEncoder? get videoEncoder => VideoEncoder.libx264;
  @override
  List<String> get warnings => const [];
}

void main() {
  if (!ffmpegOk) {
    test('needs ffmpeg', () {}, skip: 'ffmpeg not found');
    return;
  }
  late Bench b;
  late Client c;
  late RecordingEngine engine;
  late Directory media;
  late String talk, short;

  setUpAll(() {
    media = Directory.systemTemp.createTempSync('clipforge_parts_mcp_');
    talk = p.join(media.path, 'talk.mp4');
    short = p.join(media.path, 'short.mp4');
    // "Talk": a tone for 2.6 s, 0.5 s of nothing, over a faint hiss.
    const sound = "0.4*sin(2*PI*220*t)*lt(mod(t,3.1),2.6)+0.002*sin(2*PI*1370*t)";
    for (final (path, seconds) in [(talk, 200), (short, 40)]) {
      ff([
        '-f', 'lavfi', '-i', 'color=c=gray:s=160x90:r=5:d=$seconds',
        '-f', 'lavfi', '-i', "aevalsrc='$sound':s=16000:d=$seconds",
        '-c:v', 'libx264', '-preset', 'ultrafast', '-pix_fmt', 'yuv420p',
        '-c:a', 'aac', '-shortest', path,
      ]);
    }
  });
  tearDownAll(() {
    try {
      media.deleteSync(recursive: true);
    } catch (_) {}
  });

  setUp(() async {
    engine = RecordingEngine();
    b = Bench(
        exportLauncher: inProcessLauncher(() async => engine, needsFfmpeg: false));
    c = b.client;
    Clip clip(String id, String path, int ms) => Clip(
        id: id,
        type: ClipType.video,
        path: path,
        sourceDurationMs: ms,
        inMs: 0,
        outMs: ms,
        width: 1920,
        height: 1080);
    await b.seed('long', name: 'Ski day', clips: [
      clip('a', talk, 200000)
    ], titles: const [
      TitleOverlay(id: 't', text: 'Hello', startMs: 1000, endMs: 4000),
    ]);
    await b.seed('short', name: 'Hello there', clips: [clip('s', short, 40000)]);
  });
  tearDown(() => b.dispose());

  bool inFixturePause(int ms) => ms % 3100 >= 2640 && ms % 3100 <= 3060;

  group('inspect_for_instagram', () {
    test('proposals with cut times, confidence and part lengths', () async {
      final before = b.projectFile('long').readAsStringSync();
      final r = await c.ok('inspect_for_instagram', {'project_id': 'long'});
      expect(r.data['fitsInOne'], isFalse);
      expect(r.data['listened'], isTrue);
      expect(r.data['recommended'], 'one_minute');
      final proposals = (r.data['proposals'] as List).cast<Map>();
      expect([for (final x in proposals) x['proposal']],
          containsAllInOrder(['one_minute', 'longer']));
      final one = proposals.first;
      expect(one['partCount'], 4);
      final parts = (one['parts'] as List).cast<Map>();
      expect(parts.map((x) => x['part']), [1, 2, 3, 4]);
      var sum = 0;
      for (final part in parts) {
        expect(part['lengthMs'], lessThan(60000));
        sum += part['lengthMs'] as int;
      }
      expect(sum, 200000);
      final cuts = (one['cuts'] as List).cast<Map>();
      expect(cuts.length, 3);
      for (final cut in cuts) {
        expect(cut['confidence'], 'clear');
        expect(inFixturePause(cut['ms'] as int), isTrue, reason: '$cut');
        expect(cut['pauseMs'], closeTo(500, 80));
      }
      expect(one['cutsMs'], [for (final cut in cuts) cut['ms']]);
      final longer = proposals.last;
      expect(longer['partCount'], 2);
      expect(longer['limitMs'], 180000);
      expect(r.text, contains('one_minute (recommended) - One-minute parts: 4 parts of'));
      expect(r.text, contains('clear pause of'));
      expect(r.text, contains('Nothing was changed'));
      expect(b.projectFile('long').readAsStringSync(), before);
    });

    test('a short video fits in one part; a stretch of a long one', () async {
      final r = await c.ok('inspect_for_instagram', {'project_id': 'short'});
      expect(r.data['fitsInOne'], isTrue);
      expect(r.data['proposals'], isEmpty);
      expect(r.text, contains('already fits in one part'));
      final part = await c.ok('inspect_for_instagram',
          {'project_id': 'long', 'from_ms': 20000, 'to_ms': 140000});
      expect(part.data['fromMs'], 20000);
      expect(part.data['toMs'], 140000);
      final one = ((part.data['proposals'] as List).first as Map);
      for (final cut in (one['cutsMs'] as List)) {
        expect(cut, inExclusiveRange(20000, 140000));
      }
      expect(
          await c.fails('inspect_for_instagram',
              {'project_id': 'long', 'from_ms': 5000, 'to_ms': 4000}),
          contains('must be after'));
    });

    test('a file that is gone: said, and nothing is sure', () async {
      File(short).copySync(p.join(media.path, 'gone.mp4'));
      await b.seed('lost', name: 'Lost', clips: [
        Clip(
            id: 'g',
            type: ClipType.video,
            path: p.join(media.path, 'gone.mp4'),
            sourceDurationMs: 90000,
            inMs: 0,
            outMs: 90000,
            width: 1920,
            height: 1080),
      ]);
      File(p.join(media.path, 'gone.mp4')).deleteSync();
      final r = await c.ok('inspect_for_instagram', {'project_id': 'lost'});
      expect(r.data['listened'], isFalse);
      expect((r.data['warnings'] as List).join(' '),
          allOf(contains('"gone.mp4" is missing'), contains('none is sure')));
      final cut = (((r.data['proposals'] as List).first as Map)['cuts'] as List)
          .single as Map;
      expect(cut['confidence'], 'none');
    });
  });

  group('export_parts', () {
    test('one job makes the numbered files; the project is not changed; '
        'a second set never overwrites', () async {
      final before = b.projectFile('long').readAsStringSync();
      final folder = b.file('out');
      final r = await c.call(
          'export_parts', {'project_id': 'long', 'output_dir': folder}, 'tok');
      expect(r.isError, isFalse, reason: r.text);
      expect(r.data['status'], 'finished');
      expect(r.data['parts'], isTrue);
      expect(r.data['shape'], 'keep');
      expect(r.data['size'], 'full');
      final names = Directory(folder).listSync().map((e) => p.basename(e.path)).toList()
        ..sort();
      expect(names, [
        'Ski day, part 1 of 4.mp4',
        'Ski day, part 2 of 4.mp4',
        'Ski day, part 3 of 4.mp4',
        'Ski day, part 4 of 4.mp4',
      ]);
      expect(r.text, contains('The 4 part(s) are ready in:\n$folder'));
      expect(r.text, contains('The project was not changed'));
      expect(r.text, contains('ClipForge does not post'));
      // What was rendered: ranges of the project, in order, adding up.
      expect(engine.exports.length, 4);
      final cuts = (r.data['cutsMs'] as List).cast<int>();
      final bounds = [0, ...cuts, 200000];
      for (var i = 0; i < 4; i++) {
        final x = engine.exports[i];
        expect(x.project.durationMs, bounds[i + 1] - bounds[i]);
        expect(x.project.durationMs, lessThan(60000));
        expect(x.project.clips.single.inMs, bounds[i]);
        expect(x.project.clips.single.outMs, bounds[i + 1]);
        expect(x.options.quality, ExportQuality.full);
        // Keep the shape, at 1080p.
        expect(x.project.canvasSize.width, 1920);
      }
      // The title of the first seconds is in part 1 only.
      expect(engine.exports[0].project.titles.single.text, 'Hello');
      expect(engine.exports[1].project.titles, isEmpty);
      final files = (r.data['files'] as List).cast<Map>();
      expect(files.map((f) => f['label']),
          ['Part 1 of 4', 'Part 2 of 4', 'Part 3 of 4', 'Part 4 of 4']);
      expect(files.map((f) => f['durationMs']),
          [for (var i = 0; i < 4; i++) bounds[i + 1] - bounds[i]]);
      expect(b.projectFile('long').readAsStringSync(), before);
      expect((await b.store.list()).length, 2, reason: 'no project was added');
      // get_export_status knows the job; its plan file is gone.
      final id = r.data['jobId'] as String;
      final status = await c.ok('get_export_status', {'job_id': id});
      expect(status.data['parts'], isTrue);
      expect((status.data['files'] as List).length, 4);
      expect(b.tools.jobs.kitFileOf(id).existsSync(), isFalse);
      expect(Directory(folder).listSync().where((e) => e.path.contains('.part.')),
          isEmpty);

      // Again: a second set next to the first.
      final again = await c.call('export_parts',
          {'project_id': 'long', 'output_dir': folder, 'size': 'small'});
      expect(again.isError, isFalse, reason: again.text);
      expect(again.data['size'], 'small');
      expect(engine.exports.last.options.quality, ExportQuality.small);
      final all = Directory(folder).listSync().map((e) => p.basename(e.path)).toSet();
      expect(all.length, 8);
      expect(all, contains('Ski day (2), part 3 of 4.mp4'));
      expect(File(p.join(folder, 'Ski day, part 1 of 4.mp4')).readAsStringSync(),
          'pretend video');
    });

    test('the longer parts are upright; your own cuts; warnings', () async {
      final longer = await c.ok('export_parts', {
        'project_id': 'long',
        'proposal': 'longer',
        'output_dir': b.file('reels'),
      });
      expect(longer.data['shape'], 'upright');
      expect(engine.exports.length, 2);
      for (final x in engine.exports) {
        expect((x.project.canvasSize.width, x.project.canvasSize.height),
            (1080, 1920));
        expect(x.project.clips.every((k) => k.fit == FitMode.blur), isTrue);
        expect(x.project.durationMs, lessThan(180000));
      }
      expect((longer.data['planned'] as List).first,
          contains('upright with blurred sides'));
      engine.exports.clear();

      // One cut in a pause (2.85 s into a 3.1 s step), one in the tone,
      // and a part of 110 s.
      final own = await c.ok('export_parts', {
        'project_id': 'long',
        'cuts': [90040, 46300],
        'shape': 'keep',
        'output_dir': b.file('own'),
      });
      expect(own.data['cutsMs'], [46300, 90000]);
      expect([for (final x in engine.exports) x.project.durationMs],
          [46300, 43700, 110000]);
      final warnings = (own.data['warnings'] as List).join('\n');
      expect(warnings, contains('Part 3: Longer than a minute'));
      expect(warnings, contains('Cut 2 at 90000 ms is not in a pause'));
      expect(warnings, isNot(contains('Cut 1')));
      expect(File(p.join(b.file('own'), 'Ski day, part 3 of 3.mp4')).existsSync(),
          isTrue);
    });

    test('what is refused', () async {
      expect(await c.fails('export_parts', {'project_id': 'short'}),
          contains('already fits in one part'));
      expect(
          await c.fails(
              'export_parts', {'project_id': 'long', 'cuts': [250000]}),
          contains('not inside the video'));
      await b.seed('two', name: 'Two minutes', clips: [
        Clip(
            id: 'a',
            type: ClipType.video,
            path: talk,
            sourceDurationMs: 200000,
            inMs: 0,
            outMs: 120000,
            width: 1920,
            height: 1080),
      ]);
      expect(
          await c.fails('export_parts', {'project_id': 'two', 'proposal': 'longer'}),
          allOf(contains('no "longer" proposal'), contains('not longer than 3 minutes')));
      expect(engine.exports, isEmpty);
    });

    test('cancel keeps the finished parts', () async {
      engine.gate = Completer<void>();
      final folder = b.file('stop');
      final r = await c.call('export_parts',
          {'project_id': 'long', 'output_dir': folder, 'wait_seconds': 0});
      expect(r.data['status'], anyOf('starting', 'running'));
      expect(r.data['parts'], isTrue);
      expect((r.data['planned'] as List).length, 4);
      expect(r.text, contains('Making the parts has started'));
      final id = r.data['jobId'] as String;
      final stopping = c.ok('cancel_export', {'job_id': id});
      // The job looks for the request once a second.
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      engine.gate!.complete();
      await stopping;
      final end = await c.call(
          'get_export_status', {'job_id': id, 'wait_seconds': 5});
      expect(end.data['status'], 'cancelled');
      expect(end.text, contains('Making the parts was cancelled'));
      expect(Directory(folder).listSync().where((e) => e.path.contains('.part.')),
          isEmpty);
    });
  });
}
