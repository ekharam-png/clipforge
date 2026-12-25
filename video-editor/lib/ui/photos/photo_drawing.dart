import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../../core/perf_log.dart';
import '../../core/photos/photo_edit.dart';
import '../../core/photos/photo_scan.dart';
import '../../media/photos/photo_engine.dart';
import 'photo_pictures.dart';

/// A part of a picture that is [width] x [height] when whole.
typedef PictureArea = ({int width, int height, PictureWindow window});

/// What should be on the screen.
@immutable
class DrawingWish {
  const DrawingWish(this.file, this.edit, this.side,
      {this.live = false, this.whole = false, this.area, this.show = 0});
  final PhotoFile file;
  final PhotoEdit edit;

  /// The long side of the sharp picture.
  final int side;

  /// It changes all the time (a slider is dragged): small and quick.
  final bool live;

  /// Without crop and straightening.
  final bool whole;

  /// The number of a part of the photo that is painted red; 0: none.
  final int show;

  /// Zoomed in: the part that is seen, with its own pixels.
  final PictureArea? area;

  @override
  bool operator ==(Object other) =>
      other is DrawingWish &&
      other.file.stamp == file.stamp &&
      other.edit == edit &&
      other.side == side &&
      other.live == live &&
      other.whole == whole &&
      other.show == show &&
      other.area == area;
  @override
  int get hashCode => Object.hash(file.stamp, edit, side, live, whole, show, area);
}

/// A finished picture and what it shows.
class Drawn {
  Drawn(this.image, this.wish, {required this.side, this.area});
  final ui.Image image;
  final DrawingWish wish;
  final int side;
  final PictureArea? area;

  bool shows(DrawingWish w) =>
      wish.file.stamp == w.file.stamp &&
      wish.whole == w.whole &&
      wish.show == w.show &&
      wish.edit == w.edit;
}

/// Draws one photo after the other's edits as they change. One picture at a
/// time; what is not wanted any more is skipped, so the screen is never
/// more than one picture behind.
class PhotoDrawing extends ChangeNotifier {
  PhotoDrawing(this.engine);
  final PhotoEngine engine;

  /// The whole (cropped) photo; stays while the next one is drawn.
  Drawn? picture;

  /// The part that is seen when zoomed in, drawn for the same edit as
  /// [picture] or a newer one.
  Drawn? piece;

  /// Why the photo cannot be shown.
  String? problem;

  DrawingWish? _wish;
  bool _running = false, _disposed = false;

  /// The long side of a picture while dragging: as large as this computer
  /// draws about twenty times a second. (Below 720 it gains nothing.)
  int _liveSide = 960;

  void want(DrawingWish wish) {
    if (wish == _wish) return;
    if (_wish?.file.stamp != wish.file.stamp) problem = null;
    _wish = wish;
    if (!_running) _run();
  }

  Future<void> _run() async {
    _running = true;
    while (!_disposed) {
      final wish = _wish!;
      final next = _next(wish);
      if (next == null) break;
      try {
        await _draw(wish, next.$1, next.$2);
      } on PhotoEngineError catch (e) {
        if (_disposed) break;
        if (wish.file.stamp == _wish!.file.stamp) {
          problem = e.message;
          picture?.image.dispose();
          picture = null;
          _dropPiece();
          notifyListeners();
        }
        if (wish == _wish) break;
      }
    }
    _running = false;
  }

  /// What is missing: a picture with this side, or the area.
  (int, PictureArea?)? _next(DrawingWish w) {
    final have = picture != null && picture!.shows(w);
    final area = w.area;
    final small = math.min(_liveSide, w.side);
    if (area != null && picture?.wish.file.stamp == w.file.stamp) {
      final p = piece;
      if (p == null || !p.shows(w) || p.area != area) return (0, area);
      if (w.live) return null;
    }
    if (!have) return (w.live || w.side > small * 1.5 ? small : w.side, null);
    if (!w.live && picture!.side < w.side) return (w.side, null);
    return null;
  }

  /// How much of the file is decoded: enough for the part that stays.
  static int _source(DrawingWish w) {
    final c = w.whole ? CropBox.all : w.edit.crop ?? CropBox.all;
    final side = w.side / math.max(math.max(c.width, c.height), .05);
    return side > 4096 ? 0 : (side / 512).ceil() * 512;
  }

  Future<void> _draw(DrawingWish w, int side, PictureArea? area) async {
    final watch = Stopwatch()..start();
    final done = PerfLog.instance.span('photos: draw an edited photo');
    final drawn = await engine.draw(w.file, w.edit,
        side: area == null ? _source(w) : 0,
        width: area?.width ?? side,
        height: area?.height ?? side,
        window: area?.window,
        whole: w.whole,
        show: w.show);
    final image = await toImage(drawn);
    done('${drawn.width} x ${drawn.height}');
    if (_disposed || _wish!.file.stamp != w.file.stamp) {
      image.dispose();
      return;
    }
    final now = Drawn(image, w, side: side, area: area);
    if (area != null) {
      _dropPiece();
      piece = now;
    } else {
      if (piece != null && !piece!.shows(w)) _dropPiece();
      picture?.image.dispose();
      picture = now;
      if (w.live) {
        final ms = watch.elapsedMilliseconds;
        if (ms > 100) _liveSide = math.max(720, _liveSide * 3 ~/ 4);
        if (ms < 35) _liveSide = math.min(1600, _liveSide * 5 ~/ 4);
      }
    }
    notifyListeners();
  }

  void _dropPiece() {
    piece?.image.dispose();
    piece = null;
  }

  @override
  void dispose() {
    _disposed = true;
    picture?.image.dispose();
    _dropPiece();
    super.dispose();
  }
}
