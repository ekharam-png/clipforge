import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/photos/photo_edit.dart';
import '../../core/photos/photo_library.dart';
import '../../core/photos/photo_scan.dart';
import '../../media/photos/photo_engine.dart';
import '../../media/photos/photo_info.dart';
import '../../media/photos/photo_reader.dart';
import '../theme.dart';
import 'photo_drawing.dart';
import 'photo_pictures.dart';
import 'photo_session.dart' show PhotoSession;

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
    this.onFailed,
    this.engine,
    this.edit = PhotoEdit.none,
    this.live = false,
    this.show = 0,
    this.over,
  });

  final PhotoFile file;
  final PhotoReader reader;
  final PhotoThumbs thumbs;
  final PhotoZoom zoom;

  /// Set: the photo is drawn with [edit]; null: as it is in the file.
  final PhotoEngine? engine;
  final PhotoEdit edit;

  /// [edit] changes all the time (a slider is dragged).
  final bool live;

  /// The number of a part of the photo that is painted red.
  final int show;

  /// Lies exactly on the picture, and moves and zooms with it.
  final Widget? over;

  /// The picture (not only its small stand-in) is on the screen.
  final void Function(PhotoFile file)? onSharp;

  /// The picture did not come.
  final void Function(PhotoFile file)? onFailed;

  /// The size pictures are decoded in to fill [size] on this screen, in
  /// steps, so that a slightly resized window needs no new picture.
  static int sideFor(Size size, double pixelRatio) =>
      ((math.max(size.width, size.height) * pixelRatio / 256).ceil() * 256)
          .clamp(256, 4096);

  @override
  State<PhotoPane> createState() => PhotoPaneState();
}

class PhotoPaneState extends State<PhotoPane> {
  PhotoInfo? _info;

  /// The size of a RAW as it is edited: a little more than the picture
  /// inside the file shows.
  PhotoFrame? _raw;
  bool _failed = false;
  String? _told, _loaded;
  PhotoDrawing? _drawing;

  @override
  void initState() {
    super.initState();
    _load();
    _setUp();
  }

  void _setUp() {
    _drawing?.dispose();
    final engine = widget.engine;
    _drawing = engine == null
        ? null
        : (PhotoDrawing(engine)..addListener(_drawn));
  }

  /// Tests: what the picture of [file] on the screen was drawn with; null
  /// while there is none. When nothing is dragged: once it is sharp.
  @visibleForTesting
  PhotoEdit? drawnEdit(PhotoFile file) {
    final p = _drawing?.picture;
    if (p == null || p.wish.file.stamp != file.stamp) return null;
    return widget.live || p.side >= p.wish.side ? p.wish.edit : null;
  }

  void _drawn() {
    if (!mounted) return;
    final d = _drawing!;
    final p = d.picture;
    final failed = d.problem != null && _cannot == null;
    if (failed && !_failed) widget.onFailed?.call(widget.file);
    _failed = failed;
    if (p != null && !p.wish.live && p.side >= p.wish.side &&
        p.wish.file.stamp == widget.file.stamp) {
      _sharp();
    }
    setState(() {});
  }

  @override
  void dispose() {
    _drawing?.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(PhotoPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.engine != widget.engine) _setUp();
    if (oldWidget.file.stamp != widget.file.stamp ||
        (oldWidget.engine == null) != (widget.engine == null)) {
      _load();
    }
  }

  Future<void> _load() async {
    final file = widget.file;
    if (_info != null && _loaded != file.stamp) _info = null;
    _loaded = file.stamp;
    _raw = null;
    _failed = false;
    try {
      final info = await widget.reader.info(file);
      if (mounted && file.stamp == widget.file.stamp) {
        setState(() => _info = info);
      }
      final engine = widget.engine;
      if (engine != null && file.kind == PhotoKind.raw) {
        final raw = await engine.rawFrame(file);
        if (mounted && file.stamp == widget.file.stamp) {
          setState(() => _raw = raw);
        }
      }
    } catch (_) {
      // Closed meanwhile, or a RAW that cannot be edited (said by _drawn).
    }
  }

  void _sharp() {
    if (_told == widget.file.stamp) return;
    _told = widget.file.stamp;
    final file = widget.file;
    WidgetsBinding.instance
        .addPostFrameCallback((_) => widget.onSharp?.call(file));
  }

  /// Why this RAW is shown as the camera made it, without its edits.
  String? get _cannot =>
      widget.file.kind == PhotoKind.raw && _info?.best != null
          ? _drawing?.problem
          : null;

  /// Width and height the right way up, null while unknown.
  Size? get _size {
    final i = _info;
    final f = _cannot != null
        ? PhotoSession.frameOfInfo(i!)
        : _raw ?? (i == null ? null : PhotoSession.frameOfInfo(i));
    if (f == null) return null;
    final (w, h) = _shownEdit.sizeOf(f);
    return Size(w, h);
  }

  /// What the picture on the screen was drawn with: the room it gets
  /// changes together with it, not before.
  PhotoEdit get _shownEdit {
    if (widget.engine == null || _cannot != null) return PhotoEdit.none;
    final p = _drawing?.picture;
    return p != null && p.wish.file.stamp == widget.file.stamp
        ? p.wish.edit
        : widget.edit;
  }

  @override
  Widget build(BuildContext context) {
    final info = _info;
    final problem = _cannot ??
        (info == null || _raw != null && (info.problem == PhotoProblem.smallPicture ||
                info.problem == PhotoProblem.noPicture)
            ? null
            : problemText(widget.file, info));
    final size = _size;
    final nothing = info != null &&
        (size == null ||
            info.problem == PhotoProblem.missing ||
            info.problem == PhotoProblem.empty ||
            info.problem == PhotoProblem.notAPhoto ||
            info.problem == PhotoProblem.noPicture && _raw == null ||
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
                final small = widget.engine != null
                    ? null
                    : widget.thumbs.now(widget.file);
                // More pixels than the fitted picture has are needed.
                final more = math.max(shown.width, shown.height) * ratio >
                        side * 1.05 &&
                    math.max(size.width, size.height) > side;
                return ClipRect(
                  child: Stack(children: [
                    Positioned.fromRect(
                      rect: origin & shown,
                      child: Stack(fit: StackFit.expand, children: [
                        if (widget.engine != null)
                          ..._drawnLayers(origin & shown, size, side, ratio,
                              more, room),
                        if (small != null)
                          Image.file(File(small),
                              key: ValueKey('small ${widget.file.stamp}'),
                              fit: BoxFit.fill,
                              errorBuilder: (_, _, _) =>
                                  const SizedBox.shrink()),
                        if (widget.engine == null) ...[
                          _image(side, FilterQuality.medium),
                          if (more) _image(0, FilterQuality.medium),
                        ],
                        ?widget.over,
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

  /// The edited photo in [at] (its place in the pane, [size] in pixels of
  /// its own), and zoomed in the part that is seen.
  List<Widget> _drawnLayers(
      Rect at, Size size, int side, double ratio, bool more, Size room) {
    final d = _drawing!;
    if (_cannot != null) return [_image(side, FilterQuality.medium)];
    PictureArea? area;
    if (more) {
      // Not more pixels than the photo has.
      final k = math.min(1.0, at.width * ratio / size.width);
      final w = (size.width * k).round(), h = (size.height * k).round();
      final seen = (Offset.zero & room).inflate(40).intersect(at);
      // In steps, so that a small move needs no new picture.
      const step = 128;
      final x = ((seen.left - at.left) / at.width * w) ~/ step * step;
      final y = ((seen.top - at.top) / at.height * h) ~/ step * step;
      int size1(double end, int from, int all) => math.max(
          1, math.min(((end * all - from) / step).ceil() * step, all - from));
      area = (
        width: w,
        height: h,
        window: (
          x: x,
          y: y,
          width: size1((seen.right - at.left) / at.width, x, w),
          height: size1((seen.bottom - at.top) / at.height, y, h),
        ),
      );
    }
    final long = math.max(size.width, size.height).ceil();
    d.want(DrawingWish(widget.file, widget.edit, math.min(side, long),
        live: widget.live, area: area, show: widget.show));
    final p = d.picture;
    if (p == null || p.wish.file.stamp != widget.file.stamp) {
      if (widget.edit.isNone) return [_image(side, FilterQuality.medium)];
      final small = widget.thumbs.now(widget.file, widget.edit) ??
          (widget.edit.hasFrame ? null : widget.thumbs.now(widget.file));
      return [if (small != null) Image.file(File(small), fit: BoxFit.fill)];
    }
    final piece = more ? d.piece : null;
    return [
      RawImage(
          key: const ValueKey('photo-edited'),
          image: p.image,
          fit: BoxFit.fill,
          filterQuality: FilterQuality.medium),
      if (piece?.area case final a?)
        Positioned(
          left: a.window.x / a.width * at.width,
          top: a.window.y / a.height * at.height,
          width: a.window.width / a.width * at.width,
          height: a.window.height / a.height * at.height,
          child: RawImage(
              image: piece!.image,
              fit: BoxFit.fill,
              filterQuality: FilterQuality.medium),
        ),
    ];
  }

  Widget _image(int side, FilterQuality quality) => Image(
        key: ValueKey('$side ${widget.file.stamp}'),
        image: PhotoImage(widget.reader, widget.file, side: side),
        fit: BoxFit.fill,
        filterQuality: quality,
        excludeFromSemantics: true,
        frameBuilder: (_, child, frame, _) {
          if (frame != null && side != 0 && widget.engine == null) _sharp();
          return child;
        },
        errorBuilder: (_, _, _) {
          if (!_failed && (widget.engine == null || _cannot != null)) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              setState(() => _failed = true);
              widget.onFailed?.call(widget.file);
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
