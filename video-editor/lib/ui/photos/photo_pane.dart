import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/photos/photo_library.dart';
import '../../core/photos/photo_scan.dart';
import '../../media/photos/photo_info.dart';
import '../../media/photos/photo_reader.dart';
import '../theme.dart';
import 'photo_pictures.dart';

/// How far a picture is zoomed in and which point is in the middle. Two
/// panes that share one move together, also when their pictures have
/// different sizes: the point is a fraction of the picture.
class PhotoZoom extends ChangeNotifier {
  static const double max = 16;

  /// 1: the whole picture fits.
  double get scale => _scale;
  double _scale = 1;

  /// The point in the middle, 0..1 from the left and the top.
  Offset get center => _center;
  Offset _center = const Offset(.5, .5);

  void set(double scale, Offset center) {
    final s = scale.clamp(1.0, max);
    final c = s == 1
        ? const Offset(.5, .5)
        : Offset(center.dx.clamp(0, 1), center.dy.clamp(0, 1));
    if (s == _scale && c == _center) return;
    _scale = s;
    _center = c;
    notifyListeners();
  }

  void copy(PhotoZoom other) => set(other.scale, other.center);
  void fit() => set(1, _center);
}

/// One photo file, large: fits the pane, zooms with the mouse wheel or a
/// double-click, moves by dragging.
class PhotoPane extends StatefulWidget {
  const PhotoPane({
    super.key,
    required this.file,
    required this.reader,
    required this.thumbs,
    required this.zoom,
    this.onSharp,
  });

  final PhotoFile file;
  final PhotoReader reader;
  final PhotoThumbs thumbs;
  final PhotoZoom zoom;

  /// The picture (not only its small stand-in) is on the screen.
  final void Function(PhotoFile file)? onSharp;

  /// The size pictures are decoded in to fill [size] on this screen, in
  /// steps, so that a slightly resized window needs no new picture.
  static int sideFor(Size size, double pixelRatio) =>
      ((math.max(size.width, size.height) * pixelRatio / 256).ceil() * 256)
          .clamp(256, 4096);

  @override
  State<PhotoPane> createState() => _PhotoPaneState();
}

class _PhotoPaneState extends State<PhotoPane> {
  PhotoInfo? _info;
  bool _failed = false;
  String? _told;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(PhotoPane old) {
    super.didUpdateWidget(old);
    if (old.file.stamp != widget.file.stamp) _load();
  }

  Future<void> _load() async {
    final file = widget.file;
    _info = null;
    _failed = false;
    try {
      final info = await widget.reader.info(file);
      if (mounted && file.stamp == widget.file.stamp) {
        setState(() => _info = info);
      }
    } catch (_) {
      // Closed meanwhile.
    }
  }

  void _sharp() {
    if (_told == widget.file.stamp) return;
    _told = widget.file.stamp;
    final file = widget.file;
    WidgetsBinding.instance
        .addPostFrameCallback((_) => widget.onSharp?.call(file));
  }

  /// Width and height the right way up, null while unknown.
  Size? get _size {
    final i = _info;
    if (i == null) return null;
    final w = i.best?.width ?? i.width, h = i.best?.height ?? i.height;
    if (w == 0 || h == 0) return null;
    return i.orientation >= 5
        ? Size(h.toDouble(), w.toDouble())
        : Size(w.toDouble(), h.toDouble());
  }

  @override
  Widget build(BuildContext context) {
    final info = _info;
    final problem = info == null ? null : problemText(widget.file, info);
    final size = _size;
    final nothing = info != null &&
        (size == null ||
            info.problem == PhotoProblem.missing ||
            info.problem == PhotoProblem.empty ||
            info.problem == PhotoProblem.notAPhoto ||
            info.problem == PhotoProblem.noPicture ||
            _failed);
    return ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (!nothing && size != null) _picture(size),
          if (nothing)
            Center(
              child: Icon(Icons.broken_image_outlined,
                  size: 56, color: AppColors.textDim),
            ),
          if (problem != null || _failed)
            Align(
              alignment: nothing ? const Alignment(0, .25) : Alignment.topCenter,
              child: Container(
                key: const ValueKey('photo-problem'),
                margin: const EdgeInsets.all(12),
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: AppColors.panelHigh,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(problem ?? 'This picture cannot be shown.',
                    textAlign: TextAlign.center),
              ),
            ),
        ],
      ),
    );
  }

  Widget _picture(Size size) => LayoutBuilder(builder: (context, box) {
        final room = box.biggest;
        final ratio = MediaQuery.devicePixelRatioOf(context);
        final fit = math.min(room.width / size.width, room.height / size.height);
        final base = size * fit;
        final side = PhotoPane.sideFor(room, ratio);
        // One picture pixel per screen pixel.
        final full = math.max(1.0, 1 / (fit * ratio));

        Offset pointAt(Offset local) {
          final z = widget.zoom;
          final shown = base * z.scale;
          final origin = _origin(room, shown, z.center);
          return Offset((local.dx - origin.dx) / shown.width,
              (local.dy - origin.dy) / shown.height);
        }

        /// Zooms so that the point under [local] stays there.
        void zoomAt(Offset local, double scale) {
          final s = scale.clamp(1.0, PhotoZoom.max);
          final point = pointAt(local);
          final shown = base * s;
          widget.zoom.set(
              s,
              Offset(point.dx + (room.width / 2 - local.dx) / shown.width,
                  point.dy + (room.height / 2 - local.dy) / shown.height));
        }

        return Listener(
          onPointerSignal: (e) {
            if (e is! PointerScrollEvent) return;
            GestureBinding.instance.pointerSignalResolver.register(e, (_) {
              zoomAt(e.localPosition,
                  widget.zoom.scale * math.exp(-e.scrollDelta.dy / 400));
            });
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onDoubleTapDown: (d) => zoomAt(d.localPosition,
                widget.zoom.scale > 1 ? 1 : math.max(full, 2)),
            onDoubleTap: () {},
            onScaleStart: (_) => _scaleFrom = widget.zoom.scale,
            onScaleUpdate: (d) {
              final z = widget.zoom;
              if (d.scale != 1) zoomAt(d.localFocalPoint, _scaleFrom * d.scale);
              if (z.scale == 1) return;
              final shown = base * z.scale;
              // Stops where the picture ends, so that dragging back works
              // at once.
              final c = _clampCenter(room, shown, z.center);
              z.set(
                  z.scale,
                  _clampCenter(
                      room,
                      shown,
                      c -
                          Offset(d.focalPointDelta.dx / shown.width,
                              d.focalPointDelta.dy / shown.height)));
            },
            child: ListenableBuilder(
              listenable: widget.zoom,
              builder: (context, _) {
                final z = widget.zoom;
                final shown = base * z.scale;
                final origin = _origin(room, shown, z.center);
                final small = widget.thumbs.now(widget.file);
                // More pixels than the fitted picture has are needed.
                final more = math.max(shown.width, shown.height) * ratio >
                        side * 1.05 &&
                    math.max(size.width, size.height) > side;
                return ClipRect(
                  child: Stack(children: [
                    Positioned.fromRect(
                      rect: origin & shown,
                      child: Stack(fit: StackFit.expand, children: [
                        if (small != null)
                          Image.file(File(small),
                              key: ValueKey('small ${widget.file.stamp}'),
                              fit: BoxFit.fill,
                              errorBuilder: (_, _, _) =>
                                  const SizedBox.shrink()),
                        _image(side, FilterQuality.medium),
                        if (more) _image(0, FilterQuality.medium),
                      ]),
                    ),
                  ]),
                );
              },
            ),
          ),
        );
      });

  double _scaleFrom = 1;

  Widget _image(int side, FilterQuality quality) => Image(
        key: ValueKey('$side ${widget.file.stamp}'),
        image: PhotoImage(widget.reader, widget.file, side: side),
        fit: BoxFit.fill,
        filterQuality: quality,
        excludeFromSemantics: true,
        frameBuilder: (_, child, frame, _) {
          if (frame != null && side != 0) _sharp();
          return child;
        },
        errorBuilder: (_, _, _) {
          if (!_failed) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) setState(() => _failed = true);
            });
          }
          return const SizedBox.shrink();
        },
      );

  static Offset _clampCenter(Size room, Size shown, Offset c) {
    double one(double c, double room, double shown) {
      if (shown <= room) return .5;
      final half = room / shown / 2;
      return c.clamp(half, 1 - half);
    }

    return Offset(one(c.dx, room.width, shown.width),
        one(c.dy, room.height, shown.height));
  }

  static Offset _origin(Size room, Size shown, Offset center) {
    final c = _clampCenter(room, shown, center);
    return Offset(room.width / 2 - c.dx * shown.width,
        room.height / 2 - c.dy * shown.height);
  }
}

/// "RAW" / "JPEG".
String kindName(PhotoKind k) => k == PhotoKind.raw ? 'RAW' : 'JPEG';
