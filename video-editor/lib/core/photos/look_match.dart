// The light and color of an edited photo on a video clip: which settings
// of the clip (brightness, contrast, saturation, warmth) change a picture
// most like the photo's edits did. The clip then has ordinary settings,
// which the preview, the export and the user's sliders all know; what those
// four cannot do (only the shadows, only one color) is met on average.
// Pure Dart.

import 'dart:math' as math;
import 'dart:typed_data';

import '../model/look_filter.dart';

/// Settings of a clip, each -1 to 1.
class ClipLook {
  const ClipLook(this.brightness, this.contrast, this.saturation, this.warmth);
  final double brightness, contrast, saturation, warmth;

  bool get isNone =>
      brightness == 0 && contrast == 0 && saturation == 0 && warmth == 0;

  /// What it does to a color 0..1, as the preview does on HD pictures
  /// (clipColorMatrix in lib/ui/playback/look.dart; a test compares them).
  ColorMatrix3 get matrix {
    final k = 1 + .5 * contrast, s = 1 + saturation, m = k - s;
    final o = (1 - k) * .511 + 1.164 * .2 * brightness;
    const r = .2126, g = .7152, b = .0722;
    return composeColor(warmthMatrix(warmth), [
      s + m * r, m * g, m * b, o, //
      m * r, s + m * g, m * b, o,
      m * r, m * g, s + m * b, o,
    ]);
  }
}

/// [before] and [after]: the same picture (RGBA) without and with the edits.
ClipLook matchLook(Uint8List before, Uint8List after) {
  // Some 5000 points tell as much as all of them.
  final pixels = math.min(before.length, after.length) ~/ 4;
  if (pixels == 0) return const ClipLook(0, 0, 0, 0);
  final every = math.max(1, pixels ~/ 5000);
  final at = [for (var i = 0; i < pixels; i += every) i * 4];

  // How far off the settings [v] are on average. What gets white or black
  // is as white or black as the screen can show.
  double miss(List<double> v) {
    final m = ClipLook(v[0], v[1], v[2], v[3]).matrix;
    var e = 0.0;
    for (final i in at) {
      final r = before[i], g = before[i + 1], b = before[i + 2];
      for (var c = 0; c < 3; c++) {
        final x = (m[c * 4] * r + m[c * 4 + 1] * g + m[c * 4 + 2] * b +
                m[c * 4 + 3] * 255)
            .clamp(0.0, 255.0);
        final d = (x - after[i + c]) / 255;
        e += d * d;
      }
    }
    // Settings that hardly help stay at 0.
    return e / at.length + 1e-5 * v.fold(0.0, (s, t) => s + t * t);
  }

  var best = [0.0, 0.0, 0.0, 0.0];
  var least = miss(best);
  for (var step = .4; step > .004;) {
    var better = false;
    for (var i = 0; i < 4; i++) {
      for (final by in [step, -step]) {
        final t = [...best]..[i] = (best[i] + by).clamp(-1.0, 1.0);
        final e = miss(t);
        if (e < least - 1e-12) {
          best = t;
          least = e;
          better = true;
        }
      }
    }
    if (!better) step /= 2;
  }
  double tidy(double v) => v.abs() < .015 ? 0 : (v * 100).round() / 100;
  return ClipLook(tidy(best[0]), tidy(best[1]), tidy(best[2]), tidy(best[3]));
}
