import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// The track of a slider that goes both ways: empty at 0, filled from the
/// middle to where it stands. The same on the Photos page and in the video
/// editor.
class FromMiddle extends SliderTrackShape with BaseSliderTrackShape {
  const FromMiddle([this.colors]);

  /// What the two ends do, as colors on the track (blue to yellow).
  final List<Color>? colors;

  @override
  void paint(PaintingContext context, Offset offset,
      {required RenderBox parentBox,
      required SliderThemeData sliderTheme,
      required Animation<double> enableAnimation,
      required TextDirection textDirection,
      required Offset thumbCenter,
      Offset? secondaryOffset,
      bool isDiscrete = false,
      bool isEnabled = false,
      double additionalActiveTrackHeight = 0}) {
    final track = getPreferredRect(
        parentBox: parentBox, offset: offset, sliderTheme: sliderTheme);
    final canvas = context.canvas;
    final line = Paint()..color = AppColors.outline;
    if (colors != null) {
      line.shader = LinearGradient(colors: colors!).createShader(track);
    }
    canvas.drawRRect(
        RRect.fromRectAndRadius(track, const Radius.circular(2)), line);
    final middle = track.center;
    if (colors == null) {
      canvas.drawRect(
          Rect.fromLTRB(middle.dx, track.top, thumbCenter.dx, track.bottom),
          Paint()..color = AppColors.accent);
    }
    canvas.drawRect(Rect.fromCenter(center: middle, width: 2, height: 9),
        Paint()..color = AppColors.textDim);
  }
}
