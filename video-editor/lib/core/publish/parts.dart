// "Inspect my video for Instagram": a long video is shared in PARTS, and
// no part may start or end in the middle of talking. Pure Dart: the
// planners work on plain data ([TimelineSound]: the pauses of the timeline
// and a level curve), which media/timeline_sound.dart makes from the sound
// pictures of the project's files.
//
// Nothing here changes a project: a part is a RANGE of the timeline and
// [partProject] makes the project of one range in memory (the way a short
// is made, [keepTimelineRange]), which is then exported.
//
// The three plans:
//  * one-minute parts ([planEqualParts], target 55 s, never 60 s): about
//    equal parts, each cut at the best pause near its ideal place;
//  * natural breaks ([planNaturalBreaks]): cuts at the longest clear
//    pauses, so the lengths vary; no part over a minute;
//  * longer parts (the same as the first with 3 minutes, for Reels).
//
// Every cut says how sure it is ([CutConfidence]).

import 'dart:typed_data';

import '../editor/project_editor.dart';
import '../model/project.dart';
import '../transcript/speech_edits.dart' show keepTimelineRange;

/// Instagram / Facebook / WhatsApp status take a minute at a time: a part
/// is UNDER this.
const int kPartLimitMs = 60000;

/// What "One-minute parts" aims for at most (the rest is safety margin).
const int kPartTargetMs = 55000;

/// No planned part is longer than this (the file's own length is a frame
/// or two more than the timeline's).
const int kPartHardMs = 59000;

/// A video up to this long "already fits in one part".
const int kPartFitsMs = 59500;

/// "Longer parts" (Reels): under three minutes.
const int kLongPartLimitMs = 180000;
const int kLongPartTargetMs = 170000;
const int kLongPartHardMs = 178000;
const int kLongPartFitsMs = 179500;

/// Parts shorter than this are avoided.
const int kPartMinMs = 8000;

/// Cuts lie on this grid: three frames at 30 pictures a second, so the
/// parts add up to the timeline exactly.
const int kCutGridMs = 100;

/// A pause of the timeline is at least this long. (In a file's own time
/// the speech map bridges gaps under 300 ms: they are inside words. A
/// clip played faster has shorter pauses on the timeline.)
const int kPauseMinMs = 250;

/// A CLEAR pause is at least this long, in a recording whose talk stands
/// at least [kClearContrastDb] above its background.
const int kClearPauseMs = 400;
const double kClearContrastDb = 15;

/// How far from the ideal place a cut is looked for.
const int kCutSearchMs = 6000;
const int kLongCutSearchMs = 15000;

/// A cut keeps at least this much of the pause on either side.
const int kPauseEdgeMs = 100;

/// A cut is never closer than this to its neighbours when moved by hand.
const int kCutApartMs = 1000;

/// How sure a cut is.
enum CutConfidence {
  /// In a clear pause.
  clear,

  /// In a short pause, or one that hardly stands out (music under the
  /// talk).
  weak,

  /// No pause near here: at the quietest moment (or where the user put
  /// it).
  none,
}

String confidenceLabel(CutConfidence c) => switch (c) {
      CutConfidence.clear => 'Clear pause',
      CutConfidence.weak => 'Weak pause',
      CutConfidence.none => 'No pause found',
    };

/// One plain sentence about a cut.
String confidenceDetail(CutConfidence c, {bool moved = false}) => switch (c) {
      CutConfidence.clear => 'Nobody is talking here.',
      CutConfidence.weak =>
        'A short or faint pause: play it to check that no word is cut.',
      CutConfidence.none => moved
          ? 'This is not in a pause: play it to check.'
          : 'No pause near here, so the cut is at the quietest moment: '
              'play it to check.',
    };

/// A pause on the timeline.
class Pause {
  const Pause(this.startMs, this.endMs, {this.clear = true});
  final int startMs;
  final int endMs;

  /// False: short, or it hardly stands out.
  final bool clear;

  int get lengthMs => endMs - startMs;
  int get midMs => (startMs + endMs) ~/ 2;
  CutConfidence get confidence =>
      clear ? CutConfidence.clear : CutConfidence.weak;

  @override
  String toString() => 'Pause($startMs-$endMs${clear ? '' : ', weak'})';
}

int _grid(int ms) => ((ms + kCutGridMs ~/ 2) ~/ kCutGridMs) * kCutGridMs;

/// What the timeline sounds like, as far as cutting needs to know.
class TimelineSound {
  TimelineSound(this.totalMs, List<Pause> pauses,
      {this.levels, this.hopMs = 20, this.heard = true})
      : pauses = [...pauses]..sort((a, b) => a.startMs.compareTo(b.startMs));

  /// Length of the timeline.
  final int totalMs;

  /// The pauses, in time order, not overlapping.
  final List<Pause> pauses;

  /// Per [hopMs] of the timeline: how far the talk is above (+) or below
  /// (-) the level that counts as talking, in tenths of a dB. Null: not
  /// known (the quietest moment cannot be found then).
  final Int16List? levels;
  final int hopMs;

  /// False when the project has sound but none of it could be listened
  /// to (files that cannot be read): the cuts are then at equal distances
  /// and not sure. (A video without any sound is one long pause.)
  final bool heard;

  /// The pause [ms] lies in, at least [edgeMs] from its ends.
  Pause? pauseAt(int ms, {int edgeMs = 60}) {
    for (final p in pauses) {
      if (p.startMs > ms) break;
      if (ms >= p.startMs + edgeMs && ms <= p.endMs - edgeMs) return p;
      // The start and the end of the timeline are open ends of a pause.
      if (ms >= p.startMs && ms <= p.endMs) {
        if (p.startMs <= 0 && ms <= p.endMs - edgeMs) return p;
        if (p.endMs >= totalMs && ms >= p.startMs + edgeMs) return p;
      }
    }
    return null;
  }

  CutConfidence confidenceAt(int ms) =>
      pauseAt(ms)?.confidence ?? CutConfidence.none;

  /// Where to cut in [p] when the cut must lie in [lo]..[hi]: its middle,
  /// or the place nearest to it that keeps [kPauseEdgeMs] of the pause on
  /// both sides. Null when the pause does not reach into the window far
  /// enough.
  int? cutPointIn(Pause p, int lo, int hi) {
    var at = _grid(p.midMs);
    if (at < lo) at = _gridUp(lo);
    if (at > hi) at = _gridDown(hi);
    if (at < lo || at > hi) return null;
    if (at - p.startMs < kPauseEdgeMs || p.endMs - at < kPauseEdgeMs) {
      return null;
    }
    return at;
  }

  /// The quietest moment of [lo]..[hi] (the level averaged over 300 ms),
  /// on the grid; with equal levels the one nearest to [near]. [near]
  /// itself when the levels are not known.
  int quietestIn(int lo, int hi, int near) {
    final l = levels;
    final fallback = _grid(near.clamp(lo, hi));
    if (l == null || l.isEmpty || hi <= lo) return fallback;
    final half = (150 / hopMs).round().clamp(1, 1 << 20);
    double? best;
    var bestAt = fallback;
    for (var t = _gridUp(lo); t <= hi; t += kCutGridMs) {
      final c = t ~/ hopMs;
      var sum = 0, n = 0;
      for (var i = c - half; i < c + half; i++) {
        if (i < 0 || i >= l.length) continue;
        sum += l[i];
        n++;
      }
      if (n == 0) continue;
      // A little for the distance, so that equal moments choose the
      // nearest one (1 dB per 4 s).
      final score = sum / n + (t - near).abs() / 400;
      if (best == null || score < best) {
        best = score;
        bestAt = t;
      }
    }
    return bestAt;
  }

  /// The cut point of the pause nearest to [ms] between [lo] and [hi];
  /// null when there is none.
  ({int ms, Pause pause})? nearestPause(int ms, int lo, int hi) {
    ({int ms, Pause pause})? best;
    for (final p in pauses) {
      if (p.endMs < lo) continue;
      if (p.startMs > hi) break;
      // Inside the pause already: stay as near as the edges allow.
      int? at;
      final a = _gridUp(p.startMs + kPauseEdgeMs),
          b = _gridDown(p.endMs - kPauseEdgeMs);
      if (a <= b) {
        at = ms.clamp(a, b);
        if (at < lo || at > hi) at = cutPointIn(p, lo, hi);
      }
      if (at == null) continue;
      if (best == null || (at - ms).abs() < (best.ms - ms).abs()) {
        best = (ms: at, pause: p);
      }
    }
    return best;
  }
}

int _gridUp(int ms) => ((ms + kCutGridMs - 1) ~/ kCutGridMs) * kCutGridMs;
int _gridDown(int ms) => (ms ~/ kCutGridMs) * kCutGridMs;

/// One cut between two parts.
class PartCut {
  const PartCut(this.ms, this.confidence,
      {this.pause, this.moved = false, this.searched});

  /// Timeline time.
  final int ms;
  final CutConfidence confidence;

  /// The pause it lies in.
  final Pause? pause;

  /// Put here by the user.
  final bool moved;

  /// Where a planner looked for it (timeline times); null for a cut put
  /// by hand.
  final ({int fromMs, int toMs})? searched;

  Map<String, dynamic> toJson() => {
        'ms': ms,
        'confidence': confidence.name,
        if (pause != null) 'pauseMs': pause!.lengthMs,
      };

  @override
  String toString() => 'PartCut($ms, ${confidence.name})';
}

/// The best cut for the ideal place [ideal] inside [lo]..[hi]: a clear
/// pause (a longer one may be a little further away), else a weak one,
/// else the quietest moment.
PartCut pickCut(TimelineSound s, int ideal, int lo, int hi) {
  if (hi < lo) {
    final at = _grid(ideal);
    return PartCut(at, s.confidenceAt(at), pause: s.pauseAt(at));
  }
  if (!s.heard) {
    // The sound could not be listened to: equal parts, and say so.
    return PartCut(_grid(ideal.clamp(lo, hi)), CutConfidence.none);
  }
  PartCut? best(bool clear) {
    double? cost;
    PartCut? found;
    for (final p in s.pauses) {
      if (p.endMs < lo) continue;
      if (p.startMs > hi) break;
      if (p.clear != clear) continue;
      final at = s.cutPointIn(p, lo, hi);
      if (at == null) continue;
      // Two seconds of pause are worth six seconds of distance.
      final c = (at - ideal).abs() - 3.0 * (p.lengthMs > 2000 ? 2000 : p.lengthMs);
      if (cost == null || c < cost) {
        cost = c;
        found = PartCut(at, p.confidence,
            pause: p, searched: (fromMs: lo, toMs: hi));
      }
    }
    return found;
  }

  return best(true) ??
      best(false) ??
      PartCut(s.quietestIn(lo, hi, ideal), CutConfidence.none,
          searched: (fromMs: lo, toMs: hi));
}

/// Cuts for about equal parts of [fromMs]..[toMs], none longer than
/// [hardMs] and aiming for [targetMs] at most. Empty when the stretch is
/// at most [fitsMs] long.
List<PartCut> planEqualParts(
  TimelineSound s, {
  int fromMs = 0,
  int? toMs,
  int targetMs = kPartTargetMs,
  int hardMs = kPartHardMs,
  int fitsMs = kPartFitsMs,
  int searchMs = kCutSearchMs,
  int minMs = kPartMinMs,
}) {
  final to = toMs ?? s.totalMs;
  final total = to - fromMs;
  if (total <= fitsMs) return const [];
  final count = (total / targetMs).ceil().clamp(2, 1 << 20);
  final cuts = <PartCut>[];
  var prev = fromMs;
  for (var left = count; left > 1; left--) {
    final rest = to - prev;
    final ideal = prev + rest ~/ left;
    var lo = ideal - searchMs, hi = ideal + searchMs;
    // This part: not too short, never over the limit.
    if (lo < prev + minMs) lo = prev + minMs;
    if (hi > prev + hardMs) hi = prev + hardMs;
    // The parts after it must still fit - with room to look for THEIR
    // pauses: they stay at the target on average, so every later cut has
    // at least (hard - target) to search in - and not be crumbs.
    final need = to - (left - 1) * targetMs;
    if (lo < need) lo = need;
    final room = to - (left - 1) * minMs;
    if (hi > room) hi = room;
    lo = _gridUp(lo);
    hi = _gridDown(hi);
    final cut = hi < lo
        ? PartCut(_grid(ideal), s.confidenceAt(_grid(ideal)),
            pause: s.pauseAt(_grid(ideal)))
        : pickCut(s, ideal, lo, hi);
    cuts.add(cut);
    prev = cut.ms;
  }
  return cuts;
}

/// Cuts at the longest clear pauses of [fromMs]..[toMs], until no part is
/// longer than [hardMs]. Where a stretch that is too long holds no clear
/// pause, it gets the best cut there is (a weak pause, or the quietest
/// moment): that cut's [PartCut.confidence] says so.
List<PartCut> planNaturalBreaks(
  TimelineSound s, {
  int fromMs = 0,
  int? toMs,
  int targetMs = kPartTargetMs,
  int hardMs = kPartHardMs,
  int fitsMs = kPartFitsMs,
  int minMs = kPartMinMs,
}) {
  final to = toMs ?? s.totalMs;
  if (to - fromMs <= fitsMs) return const [];
  final cuts = <PartCut>[];
  void split(int a, int b, int depth) {
    final len = b - a;
    if (len <= hardMs || depth > 4000) return;
    // Not a crumb at either end; and enough of a step that a long video
    // does not end up as a row of crumbs.
    var inset = len ~/ 4;
    if (inset > 20000) inset = 20000;
    if (inset < minMs) inset = minMs;
    final lo = _gridUp(a + inset), hi = _gridDown(b - inset);
    final middle = (a + b) ~/ 2;
    PartCut? found;
    if (s.heard) {
      var bestLen = -1, bestOff = 0;
      for (final p in s.pauses) {
        if (p.endMs < lo) continue;
        if (p.startMs > hi) break;
        if (!p.clear) continue;
        final at = s.cutPointIn(p, lo, hi);
        if (at == null) continue;
        final l = p.lengthMs > 4000 ? 4000 : p.lengthMs;
        final off = (at - middle).abs();
        if (l > bestLen || (l == bestLen && off < bestOff)) {
          bestLen = l;
          bestOff = off;
          found = PartCut(at, CutConfidence.clear,
              pause: p, searched: (fromMs: lo, toMs: hi));
        }
      }
    }
    if (found == null) {
      // No clear pause in a stretch that is too long: the best there is
      // near where equal parts would cut.
      final n = (len / targetMs).ceil().clamp(2, 1 << 20);
      final ideal = a + len ~/ n;
      var l = ideal - kCutSearchMs, h = ideal + kCutSearchMs;
      if (l < lo) l = lo;
      if (h > hi) h = hi;
      if (h > a + hardMs) h = _gridDown(a + hardMs);
      found = h < l
          ? PartCut(_grid(ideal), s.confidenceAt(_grid(ideal)))
          : pickCut(s, ideal, _gridUp(l), _gridDown(h));
    }
    if (found.ms <= a || found.ms >= b) return;
    cuts.add(found);
    split(a, found.ms, depth + 1);
    split(found.ms, b, depth + 1);
  }

  split(fromMs, to, 0);
  cuts.sort((x, y) => x.ms.compareTo(y.ms));
  return cuts;
}

enum PartsKind { oneMinute, natural, longer, custom }

String partsKindLabel(PartsKind k) => switch (k) {
      PartsKind.oneMinute => 'One-minute parts',
      PartsKind.natural => 'Natural breaks',
      PartsKind.longer => 'Longer parts',
      PartsKind.custom => 'Your own cuts',
    };

/// The name a tool uses for a plan ("one_minute", "natural", "longer").
String partsKindId(PartsKind k) => switch (k) {
      PartsKind.oneMinute => 'one_minute',
      PartsKind.natural => 'natural',
      PartsKind.longer => 'longer',
      PartsKind.custom => 'custom',
    };

String partsKindDetail(PartsKind k) => switch (k) {
      PartsKind.oneMinute =>
        'About equal parts, each under a minute. For Instagram, Facebook '
            'and WhatsApp status.',
      PartsKind.natural =>
        'Cut at the longest pauses, so the lengths differ. No part over a '
            'minute.',
      PartsKind.longer => 'Each under 3 minutes, for Reels.',
      PartsKind.custom => '',
    };

/// One way of dividing a stretch of the timeline into parts.
class PartsProposal {
  PartsProposal(this.kind, this.fromMs, this.toMs, List<PartCut> cuts,
      {int? limitMs})
      : cuts = List.unmodifiable(cuts),
        limitMs = limitMs ??
            (kind == PartsKind.longer ? kLongPartLimitMs : kPartLimitMs);
  final PartsKind kind;
  final int fromMs;
  final int toMs;
  final List<PartCut> cuts;

  /// A part must be under this.
  final int limitMs;

  int get count => cuts.length + 1;

  /// fromMs, the cuts, toMs.
  List<int> get bounds => [fromMs, for (final c in cuts) c.ms, toMs];
  List<int> get lengths {
    final b = bounds;
    return [for (var i = 1; i < b.length; i++) b[i] - b[i - 1]];
  }

  bool get anyOverLimit => lengths.any((l) => l >= limitMs);

  /// Cuts that are not in a clear pause.
  int get unsureCuts =>
      cuts.where((c) => c.confidence != CutConfidence.clear).length;

  /// What to say on part [index] (0-based); null when there is nothing.
  String? partNote(int index) => partNoteOf(lengths, cuts, limitMs, index);
}

/// See [PartsProposal.partNote].
String? partNoteOf(
    List<int> lengths, List<PartCut> cuts, int limitMs, int index) {
  final limit = limitMs >= kLongPartLimitMs ? '3 minutes' : 'a minute';
  if (lengths[index] >= limitMs) {
    return 'Longer than $limit: it may be refused or cut off.';
  }
  final end = index < cuts.length ? cuts[index] : null;
  if (end != null && end.confidence == CutConfidence.none && !end.moved) {
    return 'No pause was found near its end: the cut may land in the '
        'middle of talking.';
  }
  if (lengths[index] < kPartMinMs) return 'A very short part.';
  return null;
}

/// What "Inspect my video for Instagram" found.
class PartsInspection {
  PartsInspection(this.sound, this.fromMs, this.toMs, this.proposals);
  final TimelineSound sound;
  final int fromMs;
  final int toMs;

  /// The plans worth offering, the recommended one first. Empty when the
  /// stretch [fitsInOne].
  final List<PartsProposal> proposals;

  int get lengthMs => toMs - fromMs;

  /// "This video already fits in one part."
  bool get fitsInOne => lengthMs <= kPartFitsMs;

  PartsProposal? proposal(PartsKind kind) {
    for (final p in proposals) {
      if (p.kind == kind) return p;
    }
    return null;
  }
}

/// Plans the parts of [fromMs]..[toMs] (the whole timeline by default).
/// Only plans that make sense are offered: none for a video that fits in
/// one part, "Natural breaks" only when it differs from the one-minute
/// parts, "Longer parts" only for more than three minutes.
PartsInspection inspectParts(TimelineSound s, {int? fromMs, int? toMs}) {
  var from = _grid((fromMs ?? 0).clamp(0, s.totalMs));
  var to = toMs == null ? s.totalMs : toMs.clamp(0, s.totalMs);
  if (to != s.totalMs) to = _grid(to);
  if (from >= to) {
    from = 0;
    to = s.totalMs;
  }
  final out = <PartsProposal>[];
  if (to - from > kPartFitsMs) {
    final equal = planEqualParts(s, fromMs: from, toMs: to);
    out.add(PartsProposal(PartsKind.oneMinute, from, to, equal));
    final natural = planNaturalBreaks(s, fromMs: from, toMs: to);
    bool same() {
      if (natural.length != equal.length) return false;
      for (var i = 0; i < natural.length; i++) {
        if (natural[i].ms != equal[i].ms) return false;
      }
      return true;
    }

    if (natural.isNotEmpty && !same()) {
      out.add(PartsProposal(PartsKind.natural, from, to, natural));
    }
    if (to - from > kLongPartFitsMs) {
      out.add(PartsProposal(
          PartsKind.longer,
          from,
          to,
          planEqualParts(s,
              fromMs: from,
              toMs: to,
              targetMs: kLongPartTargetMs,
              hardMs: kLongPartHardMs,
              fitsMs: kLongPartFitsMs,
              searchMs: kLongCutSearchMs)));
    }
  }
  return PartsInspection(s, from, to, out);
}

/// A proposal while the user reviews it: cuts can be moved and removed.
/// Nothing of this is in the project.
class PartsDraft {
  PartsDraft(this.sound, PartsProposal p)
      : kind = p.kind,
        fromMs = p.fromMs,
        toMs = p.toMs,
        limitMs = p.limitMs,
        cuts = [...p.cuts];

  /// From cut times given by hand (a tool): kept inside the stretch, on
  /// the grid, in order, each once.
  factory PartsDraft.fromTimes(TimelineSound sound, Iterable<int> times,
      {int fromMs = 0, int? toMs, int limitMs = kPartLimitMs}) {
    final to = toMs ?? sound.totalMs;
    final seen = <int>{};
    final sorted = [
      for (final t in times)
        if (_grid(t) > fromMs && _grid(t) < to && seen.add(_grid(t))) _grid(t),
    ]..sort();
    return PartsDraft(
        sound,
        PartsProposal(
            PartsKind.custom,
            fromMs,
            to,
            [
              for (final t in sorted)
                PartCut(t, sound.confidenceAt(t),
                    pause: sound.pauseAt(t), moved: true),
            ],
            limitMs: limitMs));
  }

  final TimelineSound sound;
  final PartsKind kind;
  final int fromMs;
  final int toMs;
  final int limitMs;
  final List<PartCut> cuts;

  int get count => cuts.length + 1;
  List<int> get bounds => [fromMs, for (final c in cuts) c.ms, toMs];
  List<int> get lengths {
    final b = bounds;
    return [for (var i = 1; i < b.length; i++) b[i] - b[i - 1]];
  }

  String? partNote(int index) => partNoteOf(lengths, cuts, limitMs, index);

  PartsProposal get proposal =>
      PartsProposal(kind, fromMs, toMs, cuts, limitMs: limitMs);

  int _lo(int i) => (i == 0 ? fromMs : cuts[i - 1].ms) + kCutApartMs;
  int _hi(int i) => (i == cuts.length - 1 ? toMs : cuts[i + 1].ms) - kCutApartMs;

  /// Puts cut [i] at [ms] (kept between its neighbours, on the grid).
  /// With [snap] it goes to the pause nearest to [ms] when one is within
  /// [snapMs]. Returns where it went.
  int moveCut(int i, int ms, {bool snap = false, int snapMs = 400}) {
    final lo = _gridUp(_lo(i)), hi = _gridDown(_hi(i));
    if (hi < lo) return cuts[i].ms;
    var at = _grid(ms.clamp(lo, hi)).clamp(lo, hi);
    if (snap) {
      final near = sound.nearestPause(at, lo, hi);
      if (near != null && (near.ms - at).abs() <= snapMs) at = near.ms;
    }
    final pause = sound.pauseAt(at);
    cuts[i] = PartCut(at, pause?.confidence ?? CutConfidence.none,
        pause: pause, moved: true);
    return at;
  }

  /// Moves cut [i] by [deltaMs], exactly (no snapping).
  int nudgeCut(int i, int deltaMs) => moveCut(i, cuts[i].ms + deltaMs);

  /// Puts cut [i] into the pause nearest to it. False when there is none
  /// between its neighbours.
  bool snapCutToPause(int i) {
    final lo = _gridUp(_lo(i)), hi = _gridDown(_hi(i));
    final near = sound.nearestPause(cuts[i].ms, lo, hi);
    if (near == null) return false;
    cuts[i] = PartCut(near.ms, near.pause.confidence,
        pause: near.pause, moved: true);
    return true;
  }

  /// How long the part would be that removing cut [i] makes.
  int mergedLength(int i) {
    final b = bounds;
    return b[i + 2] - b[i];
  }

  /// Removing cut [i] makes a part over the limit.
  bool mergeExceeds(int i) => mergedLength(i) >= limitMs;

  void removeCut(int i) => cuts.removeAt(i);
}

/// "1:05" / "0:42.5": a part's length (tenths only when not whole).
String partLength(int ms) {
  final tenths = (ms / 100).round();
  final s = tenths ~/ 10, t = tenths % 10;
  final base = '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  return t == 0 ? base : '$base.$t';
}

/// The project of the part [fromMs]..[toMs] of [project], in memory: the
/// way a short is cut out of a long video ([keepTimelineRange]: titles,
/// captions and linked voices follow; a title that runs over the cut is
/// in both parts). [project] itself is not changed. Null when the range
/// holds no video.
Project? partProject(Project project, int fromMs, int toMs) {
  if (fromMs <= 0 && toMs >= project.durationMs) return project;
  final e = ProjectEditor(project);
  return keepTimelineRange(e, fromMs, toMs) ? e.project : null;
}
