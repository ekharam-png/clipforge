import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../core/photos/photo_edit.dart';
import '../../core/photos/photo_scan.dart';
import '../../media/photos/photo_engine.dart';
import '../theme.dart';
import 'photo_drawing.dart';
import 'photo_pane.dart';

/// The shapes a crop can be locked to: width by height, lying down.
const List<(String, double)> kCropShapes = [
  ('1:1', 1),
  ('5:4', 5 / 4),
  ('4:3', 4 / 3),
  ('3:2', 3 / 2),
  ('16:9', 16 / 9),
];

/// What the crop tool is set to while it is open.
class CropTool extends ChangeNotifier {
  /// Width by height the crop keeps; null: free.
  double? get lock => _lock;
  double? _lock;
  set lock(double? v) {
    _lock = v;
    notifyListeners();
  }

  /// The straighten slider is dragged: a finer grid.
  bool get straightening => _straightening;
  bool _straightening = false;
  set straightening(bool v) {
    if (_straightening == v) return;
    _straightening = v;
    notifyListeners();
  }
}

/// Which edges of the crop follow the mouse; none of them: all move.
@immutable
class _Grip {
  const _Grip({this.x = 0, this.y = 0});

  /// -1: the left (top) edge, 1: the right (bottom) one.
  final int x, y;

  MouseCursor get cursor => switch ((x, y)) {
        (0, 0) => SystemMouseCursors.move,
        (0, _) => SystemMouseCursors.resizeUpDown,
        (_, 0) => SystemMouseCursors.resizeLeftRight,
        _ when x == y => SystemMouseCursors.resizeUpLeftDownRight,
        _ => SystemMouseCursors.resizeUpRightDownLeft,
      };
}

/// The whole photo, turned as chosen, with the crop on it.
class PhotoCropper extends StatefulWidget {
  const PhotoCropper({
    super.key,
    required this.file,
    required this.size,
    required this.edit,
    required this.engine,
    required this.tool,
    required this.onChanged,
    required this.onCommit,
    required this.onClose,
    this.onSharp,
  });
  final PhotoFile file;

  /// Of the photo as stored, the right way up.
  final PhotoFrame size;
  final PhotoEdit edit;
  final PhotoEngine engine;
  final CropTool tool;

  /// While the mouse moves; [onCommit]: it was let go.
  final ValueChanged<CropBox> onChanged;
  final VoidCallback onCommit;

  /// A double-click: the crop is as wanted.
  final VoidCallback onClose;
  final void Function(PhotoFile file)? onSharp;

  @override
  State<PhotoCropper> createState() => _PhotoCropperState();
}

class _PhotoCropperState extends State<PhotoCropper> {
  late final PhotoDrawing _drawing = PhotoDrawing(widget.engine)
    ..addListener(() {
      if (!mounted) return;
      setState(() {});
      final p = _drawing.picture;
      if (p != null && p.side >= p.wish.side) widget.onSharp?.call(p.wish.file);
    });

  _Grip? _grip;
  CropBox _from = CropBox.all;
  Offset _moved = Offset.zero;
  MouseCursor _cursor = MouseCursor.defer;

  @override
  void dispose() {
    _drawing.dispose();
    super.dispose();
  }

  PhotoFrame get _frame => widget.size.turnedBy(widget.edit.turns);
  CropBox get _crop => widget.edit.fitted(widget.size).crop ?? CropBox.all;

  static _Grip? _gripAt(Offset at, Rect crop) {
    const reach = 16.0;
    if (!crop.inflate(reach).contains(at)) return null;
    int side(double v, double from, double to) {
      // A small crop still has a middle to move it by.
      final near = math.min(reach, (to - from) / 4);
      if (v < from + near) return -1;
      return v > to - near ? 1 : 0;
    }

    return _Grip(
        x: side(at.dx, crop.left, crop.right),
        y: side(at.dy, crop.top, crop.bottom));
  }

  /// The crop when [_from] is dragged by [d] (parts of the photo).
  CropBox _dragged(Offset d) {
    final f = _frame, angle = widget.edit.angle, c = _from, g = _grip!;
    if (g.x == 0 && g.y == 0) {
      // Along an edge it still slides the other way.
      final right = f.farthest(c, c.shifted(d.dx, 0), angle);
      return f.farthest(right, right.shifted(0, d.dy), angle);
    }
    const least = .03;
    final minW = least * math.max(1, f.height / f.width);
    final minH = least * math.max(1, f.width / f.height);
    var w = math.max(minW, c.width + d.dx * g.x);
    var h = math.max(minH, c.height + d.dy * g.y);
    final lock = widget.tool.lock;
    if (lock != null) {
      // In parts of the photo: this many widths go with one height.
      final k = lock / f.shape;
      if (g.x == 0) {
        w = h * k;
      } else if (g.y == 0) {
        h = w / k;
      } else {
        w = math.max(w, h * k);
        h = w / k;
      }
    }
    // The opposite edge stays; with a fixed shape the middle does when only
    // one edge is dragged.
    (double, double) place(int grip, double from, double to, double size) =>
        switch (grip) {
          -1 => (to - size, to),
          1 => (from, from + size),
          _ => ((from + to - size) / 2, (from + to + size) / 2),
        };
    final (l, r) = place(g.x, c.left, c.right, w);
    final (t, b) = place(g.y, c.top, c.bottom, h);
    final to = CropBox(l, t, r, b);
    if (lock != null) return f.farthest(c, to, angle);
    // Free: each edge goes as far as it can by itself.
    final wide = f.farthest(c, CropBox(l, c.top, r, c.bottom), angle);
    return f.farthest(
        wide, CropBox(wide.left, t, wide.right, b), angle);
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
        color: Colors.black,
        child: ListenableBuilder(
          listenable: widget.tool,
          builder: (context, _) => LayoutBuilder(builder: (context, box) {
            final room = box.biggest;
            final f = _frame, e = widget.edit, crop = _crop;
            final a = (e.angle * math.pi / 180).abs();
            final cos = math.cos(a), sin = math.sin(a);
            const margin = 28.0;
            final k = math.max(
                .0001,
                math.min(
                    (room.width - margin * 2) / (f.width * cos + f.height * sin),
                    (room.height - margin * 2) /
                        (f.width * sin + f.height * cos)));
            final photo = Rect.fromCenter(
                center: room.center(Offset.zero),
                width: f.width * k,
                height: f.height * k);
            final at = Rect.fromLTRB(
                photo.left + crop.left * photo.width,
                photo.top + crop.top * photo.height,
                photo.left + crop.right * photo.width,
                photo.top + crop.bottom * photo.height);
            _drawing.want(DrawingWish(
                widget.file,
                e.withoutFrame._turnedTo(e.turns),
                math.min(
                    PhotoPane.sideFor(
                        room, MediaQuery.devicePixelRatioOf(context)),
                    math.max(f.width, f.height).ceil()),
                whole: true));
            final p = _drawing.picture;
            return MouseRegion(
              cursor: _cursor,
              onHover: (e) {
                final next =
                    _gripAt(e.localPosition, at)?.cursor ?? MouseCursor.defer;
                if (next != _cursor) setState(() => _cursor = next);
              },
              child: GestureDetector(
                key: const ValueKey('photo-crop'),
                behavior: HitTestBehavior.opaque,
                onDoubleTap: widget.onClose,
                onPanDown: (d) => _grip = _gripAt(d.localPosition, at),
                onPanStart: (_) {
                  _from = crop;
                  _moved = Offset.zero;
                },
                onPanUpdate: (d) {
                  if (_grip == null) return;
                  _moved += d.delta;
                  widget.onChanged(_dragged(Offset(
                      _moved.dx / photo.width, _moved.dy / photo.height)));
                },
                onPanEnd: (_) {
                  if (_grip != null) widget.onCommit();
                  _grip = null;
                },
                onPanCancel: () => _grip = null,
                child: ClipRect(
                  child: Stack(fit: StackFit.expand, children: [
                    if (p != null)
                      Positioned.fromRect(
                        rect: photo,
                        child: Transform.rotate(
                          angle: e.angle * math.pi / 180,
                          child: RawImage(
                              image: p.image,
                              fit: BoxFit.fill,
                              filterQuality: FilterQuality.medium),
                        ),
                      ),
                    if (_drawing.problem != null)
                      Center(child: Text(_drawing.problem!)),
                    CustomPaint(
                        painter: _CropPainter(at,
                            fine: widget.tool.straightening)),
                  ]),
                ),
              ),
            );
          }),
        ),
      );
}

extension on PhotoEdit {
  PhotoEdit _turnedTo(int turns) {
    var e = this;
    for (var i = 0; i < turns; i++) {
      e = e.turnedRight;
    }
    return e;
  }
}

class _CropPainter extends CustomPainter {
  const _CropPainter(this.crop, {required this.fine});
  final Rect crop;
  final bool fine;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawPath(
        Path()
          ..fillType = PathFillType.evenOdd
          ..addRect(Offset.zero & size)
          ..addRect(crop),
        Paint()..color = const Color(0xA6000000));
    final lines = fine ? 9 : 3;
    final thin = Paint()
      ..color = fine ? const Color(0x59FFFFFF) : const Color(0x80FFFFFF)
      ..strokeWidth = 1;
    for (var i = 1; i < lines; i++) {
      final x = crop.left + crop.width * i / lines;
      final y = crop.top + crop.height * i / lines;
      canvas
        ..drawLine(Offset(x, crop.top), Offset(x, crop.bottom), thin)
        ..drawLine(Offset(crop.left, y), Offset(crop.right, y), thin);
    }
    canvas.drawRect(
        crop,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = Colors.white
          ..strokeWidth = 1.5);
    final thick = Paint()
      ..color = AppColors.playhead
      ..strokeWidth = 4;
    final long = math.min(20.0, math.min(crop.width, crop.height) / 3);
    for (final (c, x, y) in [
      (crop.topLeft, 1, 1),
      (crop.topRight, -1, 1),
      (crop.bottomLeft, 1, -1),
      (crop.bottomRight, -1, -1),
    ]) {
      canvas
        ..drawLine(c - Offset(2.0 * x, 0), c + Offset(long * x, 0), thick)
        ..drawLine(c - Offset(0, 2.0 * y), c + Offset(0, long * y), thick);
    }
    for (final (c, d) in [
      (crop.topCenter, Offset(long / 2, 0)),
      (crop.bottomCenter, Offset(long / 2, 0)),
      (crop.centerLeft, Offset(0, long / 2)),
      (crop.centerRight, Offset(0, long / 2)),
    ]) {
      canvas.drawLine(c - d, c + d, thick);
    }
  }

  @override
  bool shouldRepaint(_CropPainter old) => old.crop != crop || old.fine != fine;
}
