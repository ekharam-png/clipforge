// "Inspect my video for Instagram": the three planners on made-up sound
// (pure core, no files).

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:clipforge/core/publish/parts.dart';
import 'package:flutter_test/flutter_test.dart';

/// Talk with a pause of [pauseMs] every [everyMs] (the first one after
/// [everyMs]); [clear] false: weak pauses.
TimelineSound talk(int totalMs,
    {int everyMs = 4000,
    int pauseMs = 600,
    bool clear = true,
    bool Function(int index)? weakAt}) {
  final pauses = <Pause>[];
  final levels = Int16List(totalMs ~/ 20 + 1)..fillRange(0, totalMs ~/ 20 + 1, 120);
  var n = 0;
  for (var t = everyMs; t + pauseMs < totalMs; t += everyMs) {
    final weak = !clear || (weakAt?.call(n) ?? false);
    pauses.add(Pause(t, t + pauseMs, clear: !weak));
    for (var i = t ~/ 20; i < (t + pauseMs) ~/ 20; i++) {
      levels[i] = weak ? -20 : -200;
    }
    n++;
  }
  return TimelineSound(totalMs, pauses, levels: levels);
}

/// No pause anywhere; the level dips a little every 7.3 s.
TimelineSound noPauses(int totalMs) {
  final levels = Int16List(totalMs ~/ 20 + 1);
  for (var i = 0; i < levels.length; i++) {
    final t = i * 20;
    levels[i] = (t % 7300) < 300 ? 30 : 150;
  }
  return TimelineSound(totalMs, const [], levels: levels);
}

void expectSound(PartsProposal p, {required int under}) {
  final b = p.bounds;
  for (var i = 1; i < b.length; i++) {
    expect(b[i], greaterThan(b[i - 1]), reason: 'in order: $b');
  }
  expect(p.lengths.fold<int>(0, (a, x) => a + x), p.toMs - p.fromMs,
      reason: 'the parts add up to the stretch');
  for (final l in p.lengths) {
    expect(l, lessThan(under), reason: 'lengths ${p.lengths}');
  }
  for (final c in p.cuts) {
    expect(c.ms % kCutGridMs, 0, reason: 'on the grid');
  }
}

/// No cut inside talk when it says it is in a pause.
void expectInPauses(TimelineSound s, PartsProposal p) {
  for (final c in p.cuts) {
    if (c.confidence == CutConfidence.none) continue;
    final pause = s.pauses.where((x) => c.ms > x.startMs && c.ms < x.endMs);
    expect(pause, isNotEmpty, reason: 'cut ${c.ms} is in a pause');
    expect(c.ms - pause.first.startMs, greaterThanOrEqualTo(kPauseEdgeMs));
    expect(pause.first.endMs - c.ms, greaterThanOrEqualTo(kPauseEdgeMs));
  }
}

void main() {
  const s = 1000, min = 60000;

  group('what is offered', () {
    test('35 s: already fits in one part, nothing to choose', () {
      final r = inspectParts(talk(35 * s));
      expect(r.fitsInOne, isTrue);
      expect(r.proposals, isEmpty);
    });

    test('59.4 s still fits; 61 s does not', () {
      expect(inspectParts(talk(59400)).fitsInOne, isTrue);
      final r = inspectParts(talk(61 * s));
      expect(r.fitsInOne, isFalse);
      expect(r.proposals.first.kind, PartsKind.oneMinute);
      expect(r.proposals.first.count, 2);
      expectSound(r.proposals.first, under: min);
      // About equal: both near 30 s.
      for (final l in r.proposals.first.lengths) {
        expect(l, inInclusiveRange(24 * s, 37 * s));
      }
      expect(r.proposal(PartsKind.longer), isNull);
    });

    test('2 minutes: no "Longer parts"', () {
      final r = inspectParts(talk(2 * min));
      expect(r.proposal(PartsKind.oneMinute), isNotNull);
      expect(r.proposal(PartsKind.longer), isNull);
    });

    test('4 minutes: all three, the one-minute parts first', () {
      final sound = talk(4 * min,
          everyMs: 3700, weakAt: (i) => i % 3 != 0, pauseMs: 500);
      // A few long pauses for the natural breaks.
      final withLong = TimelineSound(
          sound.totalMs,
          [
            ...sound.pauses.where((p) =>
                (p.endMs < 41000 || p.startMs > 44000) &&
                (p.endMs < 131000 || p.startMs > 135000) &&
                (p.endMs < 171000 || p.startMs > 175000)),
            const Pause(41000, 44000),
            const Pause(131000, 135000),
            const Pause(171000, 175000),
          ],
          levels: sound.levels);
      final r = inspectParts(withLong);
      expect([for (final p in r.proposals) p.kind],
          [PartsKind.oneMinute, PartsKind.natural, PartsKind.longer]);
      final one = r.proposal(PartsKind.oneMinute)!;
      expect(one.count, 5);
      expectSound(one, under: min);
      expectInPauses(withLong, one);
      final natural = r.proposal(PartsKind.natural)!;
      expectSound(natural, under: min);
      expectInPauses(withLong, natural);
      // The long pauses are where it cuts.
      final at = [for (final c in natural.cuts) c.ms];
      expect(at, containsAll([42500, 133000, 173000]));
      final longer = r.proposal(PartsKind.longer)!;
      expect(longer.count, 2);
      expectSound(longer, under: 3 * min);
      expectInPauses(withLong, longer);
    });

    test('45 minutes', () {
      final sound = talk(45 * min, everyMs: 5300, pauseMs: 700);
      final clock = Stopwatch()..start();
      final r = inspectParts(sound);
      expect(clock.elapsedMilliseconds, lessThan(3000));
      final one = r.proposal(PartsKind.oneMinute)!;
      expect(one.count, (45 * min / kPartTargetMs).ceil());
      expectSound(one, under: min);
      expectInPauses(sound, one);
      expect(one.unsureCuts, 0);
      for (final l in one.lengths) {
        expect(l, lessThanOrEqualTo(kPartHardMs));
        expect(l, greaterThan(40 * s));
      }
      final longer = r.proposal(PartsKind.longer)!;
      expect(longer.count, (45 * min / kLongPartTargetMs).ceil());
      expectSound(longer, under: 3 * min);
      // All pauses are alike: natural breaks may or may not differ, but
      // when offered they hold the limit.
      final natural = r.proposal(PartsKind.natural);
      if (natural != null) {
        expectSound(natural, under: min);
        expectInPauses(sound, natural);
        for (final l in natural.lengths) {
          expect(l, greaterThanOrEqualTo(kPartMinMs));
        }
      }
    });
  });

  group('one-minute parts', () {
    test('about equal, each under 60 s, at the pause near the ideal place', () {
      final sound = talk(200 * s, everyMs: 4000);
      final p = inspectParts(sound).proposal(PartsKind.oneMinute)!;
      expect(p.count, 4);
      expectSound(p, under: min);
      expectInPauses(sound, p);
      for (final c in p.cuts) {
        expect(c.confidence, CutConfidence.clear);
        // The middle of its pause.
        expect(c.ms, c.pause!.midMs);
      }
      for (final l in p.lengths) {
        expect((l - 50 * s).abs(), lessThan(7 * s));
      }
    });

    test('a clear pause is taken before a weak one that is nearer', () {
      // Ideal 45 s (90 s in two). Weak pause at 45 s, clear one at 48 s.
      final sound = TimelineSound(90 * s, const [
        Pause(44800, 45200, clear: false),
        Pause(48000, 48600),
      ]);
      final p = inspectParts(sound).proposal(PartsKind.oneMinute)!;
      expect(p.cuts.single.ms, 48300);
      expect(p.cuts.single.confidence, CutConfidence.clear);
    });

    test('no pauses at all: the quietest moment, and it says so', () {
      final sound = noPauses(150 * s);
      final p = inspectParts(sound).proposal(PartsKind.oneMinute)!;
      expect(p.count, 3);
      expectSound(p, under: min);
      for (final c in p.cuts) {
        expect(c.confidence, CutConfidence.none);
        // In one of the dips (every 7.3 s, 300 ms long).
        expect(c.ms % 7300, lessThanOrEqualTo(300), reason: '${c.ms}');
      }
      expect(p.unsureCuts, 2);
      expect(p.partNote(0), contains('No pause was found'));
      expect(p.partNote(2), isNull);
    });

    test('no levels either: equal parts', () {
      final p = inspectParts(TimelineSound(100 * s, const []))
          .proposal(PartsKind.oneMinute)!;
      expect(p.cuts.single.ms, 50 * s);
      expect(p.cuts.single.confidence, CutConfidence.none);
    });

    test('sound that could not be listened to: equal parts, not sure', () {
      final p = inspectParts(TimelineSound(100 * s, const [], heard: false))
          .proposal(PartsKind.oneMinute)!;
      expect(p.cuts.single.ms, 50 * s);
      expect(p.cuts.single.confidence, CutConfidence.none);
    });

    test('one long pause: the cut stays inside it, near the ideal place', () {
      // Talk, 20 s of nothing from 50 s to 70 s, talk. 2 parts of 100 s
      // are not allowed (60 s), so 2 parts: ideal 50 s.
      final sound = TimelineSound(100 * s, const [Pause(50000, 70000)]);
      final p = inspectParts(sound).proposal(PartsKind.oneMinute)!;
      expect(p.count, 2);
      expectSound(p, under: min);
      final c = p.cuts.single;
      expect(c.confidence, CutConfidence.clear);
      expect(c.ms, inInclusiveRange(50100, 56000));
    });

    test('a video without sound is one long pause', () {
      final sound = TimelineSound(130 * s, const [Pause(0, 130000)]);
      final p = inspectParts(sound).proposal(PartsKind.oneMinute)!;
      expect(p.count, 3);
      expectSound(p, under: min);
      expect(p.unsureCuts, 0);
    });

    test('music-like sound with weak pauses: weak, still in the pauses', () {
      final sound = talk(170 * s, everyMs: 3100, pauseMs: 340, clear: false);
      final p = inspectParts(sound).proposal(PartsKind.oneMinute)!;
      expectSound(p, under: min);
      expectInPauses(sound, p);
      for (final c in p.cuts) {
        expect(c.confidence, CutConfidence.weak);
      }
      expect(p.unsureCuts, p.cuts.length);
    });

    test('never inside talk when a pause exists in the search window', () {
      final random = math.Random(7);
      var unsure = 0, cuts = 0;
      for (var round = 0; round < 80; round++) {
        final total = 61 * s + random.nextInt(20 * min);
        // Dense talk in even rounds (a pause at least every 3.9 s, so in
        // every search window); long talk without pauses in odd ones.
        final longest = round.isEven ? 2000 : 14000;
        final pauses = <Pause>[];
        var t = 500 + random.nextInt(3000);
        while (t < total - 1000) {
          final len = 300 + random.nextInt(1500);
          if (t + len >= total) break;
          pauses.add(Pause(t, t + len, clear: random.nextInt(4) != 0));
          t += len + 400 + random.nextInt(longest);
        }
        final sound = TimelineSound(total, pauses);
        final r = inspectParts(sound);
        for (final p in r.proposals) {
          expectSound(p,
              under: p.kind == PartsKind.longer ? 3 * min : min);
          expectInPauses(sound, p);
          for (final c in p.cuts) {
            cuts++;
            final w = c.searched!;
            // The window is never narrower than hard - target.
            if (p.kind != PartsKind.natural) {
              expect(w.toMs - w.fromMs, greaterThanOrEqualTo(3900),
                  reason: 'round $round ${p.kind} ${c.ms}');
            }
            if (c.confidence == CutConfidence.clear) continue;
            unsure++;
            // Not sure: then the window held no (clear) pause to cut in.
            for (final x in sound.pauses) {
              if (c.confidence == CutConfidence.weak && !x.clear) continue;
              expect(sound.cutPointIn(x, w.fromMs, w.toMs), isNull,
                  reason: 'round $round ${p.kind}: cut ${c.ms} is '
                      '${c.confidence.name} although $x is in its window');
            }
            if (round.isEven && p.kind != PartsKind.natural) {
              expect(c.confidence, isNot(CutConfidence.none),
                  reason: 'round $round ${p.kind} cut ${c.ms} of $total');
            }
          }
        }
      }
      expect(cuts, greaterThan(500));
      expect(unsure, greaterThan(0));
    });
  });

  group('natural breaks', () {
    test('cuts at the longest pauses; lengths vary; none over a minute', () {
      final base = talk(170 * s, everyMs: 3000, pauseMs: 400);
      final sound = TimelineSound(170 * s, [
        ...base.pauses.where((p) =>
            (p.endMs < 37000 || p.startMs > 41000) &&
            (p.endMs < 88000 || p.startMs > 93000)),
        const Pause(38000, 40000),
        const Pause(89000, 92000),
      ]);
      final p = planNaturalBreaks(sound);
      final at = [for (final c in p) c.ms];
      expect(at, containsAll([39000, 90500]));
      final proposal = PartsProposal(PartsKind.natural, 0, 170 * s, p);
      expectSound(proposal, under: min);
      expectInPauses(sound, proposal);
      for (final l in proposal.lengths) {
        expect(l, greaterThanOrEqualTo(kPartMinMs));
      }
      expect(proposal.lengths.toSet().length, greaterThan(1));
    });

    test('a stretch without a clear pause gets the best cut and says so', () {
      // A clear pause only in the first 30 s; then weak ones until 60 s
      // and nothing after.
      final sound = TimelineSound(
          190 * s,
          [
            const Pause(20000, 21000),
            for (var t = 33000; t < 60000; t += 5000)
              Pause(t, t + 350, clear: false),
          ],
          levels: noPauses(190 * s).levels);
      final cuts = planNaturalBreaks(sound);
      final p = PartsProposal(PartsKind.natural, 0, 190 * s, cuts);
      expectSound(p, under: min);
      expect(cuts.any((c) => c.confidence == CutConfidence.weak), isTrue);
      expect(cuts.any((c) => c.confidence == CutConfidence.none), isTrue);
      final unsure =
          cuts.indexWhere((c) => c.confidence == CutConfidence.none);
      expect(p.partNote(unsure), contains('No pause was found'));
    });

    test('no part shorter than 8 s, also with a long pause near the start', () {
      final sound = TimelineSound(100 * s, const [
        Pause(2000, 6000),
        Pause(47000, 47500),
        Pause(95000, 99000),
      ]);
      final cuts = planNaturalBreaks(sound);
      expect([for (final c in cuts) c.ms], [47300]);
    });

    test('not offered when it is the same as the one-minute parts', () {
      final sound = TimelineSound(100 * s, const [Pause(49000, 51000)]);
      final r = inspectParts(sound);
      expect([for (final p in r.proposals) p.kind], [PartsKind.oneMinute]);
    });
  });

  group('longer parts', () {
    test('each under 3 minutes', () {
      final sound = talk(10 * min, everyMs: 6100, pauseMs: 800);
      final p = inspectParts(sound).proposal(PartsKind.longer)!;
      expect(p.count, 4);
      expect(p.limitMs, kLongPartLimitMs);
      expectSound(p, under: 3 * min);
      expectInPauses(sound, p);
      for (final l in p.lengths) {
        expect(l, lessThanOrEqualTo(kLongPartHardMs));
      }
    });

    test('3 minutes and a second: two parts', () {
      final p = inspectParts(talk(181 * s)).proposal(PartsKind.longer)!;
      expect(p.count, 2);
    });
  });

  group('a selected part limits the inspection', () {
    test('cuts only inside it; the lengths add up to it', () {
      final sound = talk(10 * min);
      final r = inspectParts(sound, fromMs: 60000, toMs: 260000);
      expect(r.fromMs, 60000);
      expect(r.toMs, 260000);
      final p = r.proposals.first;
      expectSound(p, under: min);
      expect(p.cuts.first.ms, greaterThan(60000));
      expect(p.cuts.last.ms, lessThan(260000));
    });

    test('a short selection fits in one part', () {
      expect(inspectParts(talk(10 * min), fromMs: 5000, toMs: 45000).fitsInOne,
          isTrue);
    });
  });

  group('review: moving and removing cuts', () {
    PartsDraft draft() {
      final sound = talk(200 * s, everyMs: 4000);
      return PartsDraft(
          sound, inspectParts(sound).proposal(PartsKind.oneMinute)!);
    }

    test('nudging moves exactly and re-reads the confidence', () {
      final d = draft();
      final was = d.cuts[0].ms;
      expect(d.nudgeCut(0, 100), was + 100);
      expect(d.cuts[0].confidence, CutConfidence.clear);
      expect(d.nudgeCut(0, 500), was + 600);
      expect(d.cuts[0].confidence, CutConfidence.none);
      expect(d.cuts[0].moved, isTrue);
      expect(confidenceDetail(d.cuts[0].confidence, moved: true),
          contains('not in a pause'));
      expect(d.lengths.fold<int>(0, (a, b) => a + b), 200 * s);
    });

    test('dragging snaps to the nearest pause', () {
      final d = draft();
      // Pauses are at 4 s steps, 600 ms long: 60.0..60.6.
      expect(d.moveCut(0, 59800, snap: true), 60100);
      expect(d.cuts[0].confidence, CutConfidence.clear);
      // Far from any pause: stays where it was put.
      expect(d.moveCut(0, 58000, snap: true), 58000);
      expect(d.cuts[0].confidence, CutConfidence.none);
      expect(d.snapCutToPause(0), isTrue);
      expect(d.cuts[0].ms, anyOf(56500, 60100));
      expect(d.cuts[0].confidence, CutConfidence.clear);
    });

    test('a cut cannot pass its neighbours or leave the video', () {
      final d = draft();
      final next = d.cuts[1].ms;
      expect(d.moveCut(0, next + 5000), next - kCutApartMs);
      expect(d.moveCut(0, -5000), kCutApartMs);
      final last = d.cuts.length - 1;
      expect(d.moveCut(last, 999999), 200 * s - kCutApartMs);
    });

    test('removing a cut merges two parts and warns over the limit', () {
      final d = draft();
      expect(d.count, 4);
      expect(d.mergeExceeds(0), isTrue);
      final merged = d.mergedLength(0);
      d.removeCut(0);
      expect(d.count, 3);
      expect(d.lengths.first, merged);
      expect(d.partNote(0), contains('Longer than a minute'));
      expect(d.proposal.anyOverLimit, isTrue);
    });

    test('cut times given by hand', () {
      final sound = talk(200 * s, everyMs: 4000);
      final d =
          PartsDraft.fromTimes(sound, [120040, 60300, 60300, 0, 999999]);
      expect([for (final c in d.cuts) c.ms], [60300, 120000]);
      expect(d.cuts[0].confidence, CutConfidence.clear);
      expect(d.cuts[1].confidence, CutConfidence.none);
    });
  });

  test('lengths in words', () {
    expect(partLength(65000), '1:05');
    expect(partLength(42500), '0:42.5');
    expect(partLength(59960), '1:00');
  });
}
