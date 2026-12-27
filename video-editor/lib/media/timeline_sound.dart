// Pure Dart: where the TIMELINE pauses, for "Inspect my video for
// Instagram" (core/publish/parts.dart).
//
// ROUTE (decided): the sound pictures of the project's FILES, mapped
// through the timeline - not a listen to the mixed sound. Reasons:
//  * the pictures and the speech rule already exist (sound_peaks.dart,
//    speech_map.dart: floor = 10th percentile of the file's own levels,
//    talk = above floor + 35 % of the span, gaps under 300 ms bridged,
//    microphones recorded together compared for bleed) and are kept on
//    disk, so an inspection costs no render of the timeline - on a phone
//    a 45-minute mix would be minutes of work before the first answer;
//  * MUSIC that was added in the editor sits on its own row, so it can be
//    LEFT OUT: the pauses are looked for in the talk (the videos' own
//    sound and the voice rows) however loud the music under it is. The
//    mixed sound cannot tell them apart;
//  * cuts, trims, speed, linked voices and "Silence" on a part need no
//    bookkeeping: the stretches are in file time and go through each
//    item's in / out / speed / place ([stretchesOnTimeline]).
// What it cannot know: music INSIDE a recording (a clip filmed with music
// playing). There the pauses hardly stand out and are called weak.
//
// Only when the project has no talk at all (photos with music) are the
// music rows listened to instead.

import 'dart:typed_data';

import '../core/model/project.dart';
import '../core/publish/parts.dart';
import 'sound_peaks_job.dart';
import 'speech_map.dart';

/// A stretch that is turned down to this or less counts as quiet.
const double kSilencedLevel = 0.25;

class _Source {
  _Source(this.path, this.track,
      {required this.startMs,
      required this.inMs,
      required this.outMs,
      required this.speed,
      required this.quiet,
      this.voice});
  final String path;
  final int track;
  final int startMs;
  final int inMs;
  final int outMs;
  final double speed;
  final List<QuietRange> quiet;

  /// The sound item, for a voice (microphones recorded together are
  /// compared).
  final AudioClip? voice;

  double get rate => speed <= 0 || speed.isNaN ? 1.0 : speed;
  int get endMs => startMs + ((outMs - inMs) / rate).round();
}

/// The sounds the pauses are looked for in: what is HEARD of the videos'
/// own sound and of the voice rows; when there is none of either, the
/// other sound rows (music).
List<_Source> _sources(Project p) {
  final out = <_Source>[];
  final videoGain = p.trackGain(p.videoSound);
  if (videoGain > 0) {
    for (var i = 0; i < p.clips.length; i++) {
      final c = p.clips[i];
      if (c.type != ClipType.video || !c.hasAudio || c.muted) continue;
      if (c.volume <= 0) continue;
      out.add(_Source(c.path, c.audioTrackInUse,
          startMs: p.clipStartMs(i),
          inMs: c.inMs,
          outMs: c.outMs,
          speed: c.speed,
          quiet: c.quiet));
    }
  }
  final speech = {
    for (final t in p.soundTracks)
      if (t.speech) t.id,
  };
  bool heard(AudioClip a) =>
      !a.looped && a.volume > 0 && p.trackGainOf(a.trackId) > 0;
  _Source of(AudioClip a, {bool voice = false}) =>
      _Source(a.path, a.soundClip.audioTrackInUse,
          startMs: a.startMs,
          inMs: a.inMs,
          outMs: a.outMs,
          speed: a.speed,
          quiet: a.quiet,
          voice: voice ? a : null);
  for (final a in p.audio) {
    if (!heard(a)) continue;
    if (a.isVoice || a.isSeparated || speech.contains(a.trackId)) {
      out.add(of(a, voice: a.isVoice || speech.contains(a.trackId)));
    }
  }
  if (out.isNotEmpty) return out;
  return [
    for (final a in p.audio)
      if (heard(a)) of(a),
  ];
}

/// The files (and audio streams) whose sound pictures [timelineSoundOf]
/// needs for [p], each once.
List<({String path, int track})> timelineSoundsOf(Project p) {
  final seen = <String>{};
  final out = <({String path, int track})>[];
  void add(String path, int track) {
    if (seen.add('$path|$track')) out.add((path: path, track: track));
  }

  final sources = _sources(p);
  for (final s in sources) {
    add(s.path, s.track);
  }
  // Microphones recorded together are compared, also a muted one.
  if (sources.any((s) => s.voice?.isVoice ?? false)) {
    for (final a in p.audio) {
      if (a.isVoice && !a.looped) add(a.path, a.soundClip.audioTrackInUse);
    }
  }
  return out;
}

final Expando<SpeechLevels> _levels = Expando('timeline sound levels');

/// [file] without the stretches of [quiet] that are turned (almost) off.
List<TimeRange> _without(List<TimeRange> file, List<QuietRange> quiet) {
  final off = [
    for (final q in quiet)
      if (q.level <= kSilencedLevel && q.toMs > q.fromMs) q,
  ];
  if (off.isEmpty) return file;
  var now = file;
  for (final q in off) {
    final next = <TimeRange>[];
    for (final r in now) {
      if (q.toMs <= r.startMs || q.fromMs >= r.endMs) {
        next.add(r);
        continue;
      }
      if (q.fromMs > r.startMs) next.add((startMs: r.startMs, endMs: q.fromMs));
      if (q.toMs < r.endMs) next.add((startMs: q.toMs, endMs: r.endMs));
    }
    now = next;
  }
  return now;
}

/// The pauses and the level curve of [p]'s timeline, from the sound
/// pictures [lookup] has (a sound without a picture is left out; with no
/// picture at all the result is not [TimelineSound.heard]).
TimelineSound timelineSoundOf(Project p, PeaksLookup lookup,
    [SpeechCache? cache]) {
  final total = p.durationMs;
  final c = cache ?? SpeechCache();
  final resolver = SpeechResolver(p, lookup, c);
  const hop = kPeakHopMs;
  final n = total ~/ hop + 1;
  // Silence until something is heard.
  final levels = Int16List(n)..fillRange(0, n, -600);
  // The smallest "talk above background" of the sounds heard at each
  // hop, in dB (255: none).
  final contrast = Uint8List(n)..fillRange(0, n, 255);
  final talk = <TimeRange>[];
  var heard = false;
  final sources = _sources(p);
  if (sources.isEmpty) {
    // No sound at all: one long pause.
    return TimelineSound(total, [Pause(0, total)], hopMs: hop);
  }
  for (final s in sources) {
    final peaks = lookup(s.path, s.track);
    if (peaks == null) continue;
    heard = true;
    final voice = s.voice;
    final file = (voice == null ? null : resolver.fileStretches(voice)) ??
        c.single(peaks);
    talk.addAll(stretchesOnTimeline(_without(file, s.quiet),
        startMs: s.startMs, inMs: s.inMs, outMs: s.outMs, speed: s.rate));
    final l = _levels[peaks] ??= analyseSpeechLevels(peaks);
    if (!l.hasSpeech) continue;
    final span = (l.loudDb - l.floorDb).round().clamp(0, 254);
    final a = (s.startMs < 0 ? 0 : s.startMs) ~/ hop;
    final b = (s.endMs > total ? total : s.endMs) ~/ hop;
    for (var i = a; i < b && i < n; i++) {
      final src = s.inMs + ((i * hop - s.startMs) * s.rate).round();
      final k = src ~/ peaks.hopMs;
      if (k < 0 || k >= peaks.length) continue;
      if (s.quiet.isNotEmpty && quietGainAt(s.quiet, src) <= kSilencedLevel) {
        continue;
      }
      final above =
          ((SoundPeaks.dbOf(peaks.levels[k]) - l.thresholdDb) * 10).round();
      if (above > levels[i]) levels[i] = above.clamp(-600, 600);
      if (span < contrast[i]) contrast[i] = span;
    }
  }
  if (!heard) {
    return TimelineSound(total, const [], hopMs: hop, heard: false);
  }
  final merged = [...talk]..sort((x, y) => x.startMs.compareTo(y.startMs));
  final pauses = <Pause>[];
  void pause(int from, int to) {
    if (to - from < kPauseMinMs) return;
    var least = 255;
    for (var i = from ~/ hop; i < to ~/ hop && i < n; i++) {
      if (contrast[i] < least) least = contrast[i];
    }
    pauses.add(Pause(from, to,
        clear: to - from >= kClearPauseMs && least >= kClearContrastDb));
  }

  var at = 0;
  for (final t in merged) {
    if (t.startMs > at) pause(at, t.startMs > total ? total : t.startMs);
    if (t.endMs > at) at = t.endMs;
  }
  if (total > at) pause(at, total);
  return TimelineSound(total, pauses, levels: levels, hopMs: hop);
}

/// [timelineSoundOf] for a project whose pictures are not (all) at hand:
/// the missing ones are read with [engine] (kept in [cacheDir], so the
/// next inspection is immediate). [known] gives pictures already in
/// memory. A file that cannot be read is left out.
Future<TimelineSound> listenToTimeline(
  Project p,
  SoundPeaksEngine engine, {
  String? cacheDir,
  SoundPeaks? Function(String path, int track)? known,
  void Function(int done, int count)? onProgress,
  bool Function()? cancelled,
}) async {
  final wanted = timelineSoundsOf(p);
  final peaks = <String, SoundPeaks>{};
  for (var i = 0; i < wanted.length; i++) {
    if (cancelled?.call() ?? false) break;
    onProgress?.call(i, wanted.length);
    final w = wanted[i];
    var found = known?.call(w.path, w.track);
    if (found == null) {
      try {
        found = await engine.soundPeaks(w.path,
            audioTrack: w.track, cacheDir: cacheDir);
      } catch (_) {
        found = null;
      }
    }
    if (found != null) peaks['${w.path}|${w.track}'] = found;
  }
  onProgress?.call(wanted.length, wanted.length);
  return timelineSoundOf(p, (path, track) => peaks['$path|$track']);
}
