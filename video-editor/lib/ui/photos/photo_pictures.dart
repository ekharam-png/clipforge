import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../../core/photos/photo_library.dart';
import '../../core/photos/photo_scan.dart';
import '../../media/photos/photo_cache.dart';
import '../../media/photos/photo_info.dart';
import '../../media/photos/photo_reader.dart';

// The pictures of the Photos page. Files are read on the reader's own
// isolates and decoded on Flutter's own background threads; the screen's
// thread only puts finished pictures on the screen.

/// The long side of the small pictures in the grid.
const int kThumbSide = 400;

/// A picture inside a RAW file up to this size is kept as it is instead of
/// being made smaller.
const int _keepAsIs = 1000;

/// A photo file as a picture of at most [side] pixels on its long side
/// (0: every pixel). RAW files show the camera's JPEG inside.
@immutable
class PhotoImage extends ImageProvider<PhotoImage> {
  const PhotoImage(this.reader, this.file, {this.side = 0});
  final PhotoReader reader;
  final PhotoFile file;
  final int side;

  @override
  Future<PhotoImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(PhotoImage key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(_load(decode).then((i) => ImageInfo(image: i)));

  Future<ui.Image> _load(ImageDecoderCallback decode) async {
    try {
      final bytes =
          await reader.picture(file, minSide: side == 0 ? null : side);
      if (bytes == null || bytes.isEmpty) throw const NoPicture();
      return await decodePhoto(bytes, side, decode: decode);
    } catch (_) {
      // Not remembered: the file may be back next time.
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(this));
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is PhotoImage && other.file.stamp == file.stamp && other.side == side;

  @override
  int get hashCode => Object.hash(file.stamp, side);
}

class NoPicture implements Exception {
  const NoPicture();
}

/// Decodes [bytes], turned the right way up, to [side] at most.
Future<ui.Image> decodePhoto(Uint8List bytes, int side,
    {ImageDecoderCallback? decode}) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  ui.TargetImageSize size(int w, int h) {
    final (tw, th) = fitSide(w, h, side);
    return ui.TargetImageSize(width: tw, height: th);
  }

  final codec = await (decode == null
      ? ui.instantiateImageCodecWithSize(buffer, getTargetSize: size)
      : decode(buffer, getTargetSize: size));
  try {
    return (await codec.getNextFrame()).image;
  } finally {
    codec.dispose();
  }
}

/// Makes the small pictures and keeps them in [cache]. What is on the
/// screen comes first (the newest request first), then the rest.
class PhotoThumbs {
  PhotoThumbs(this.reader, this.cache, {this.parallel = 4});
  final PhotoReader reader;
  final PhotoCache cache;
  final int parallel;

  final Map<String, Future<String?>> _made = {};
  final Map<String, String?> _done = {};
  final List<Completer<void>> _soon = [];
  final List<Completer<void>> _later = [];
  int _running = 0;
  int _round = 0;
  bool _paused = false;

  bool get busy => _later.isNotEmpty || _soon.isNotEmpty;
  void pause() => _paused = true;
  void resume() {
    _paused = false;
    _next();
  }

  /// The small picture of [file] when it is there already.
  String? now(PhotoFile file) => _done[file.stamp];

  /// Makes the small picture of [file] (once) and tells where it is; null
  /// when the file has nothing to show.
  Future<String?> get(PhotoFile file) {
    final waiting = _made[file.stamp];
    if (waiting != null) return waiting;
    return _made[file.stamp] = _make(file, _soon);
  }

  /// Makes the small pictures of all [files] while nothing else is needed.
  /// Completes when they are all there.
  Future<void> makeAll(List<PhotoFile> files) => Future.wait([
        for (final f in files)
          if (!_made.containsKey(f.stamp)) _ahead(f),
      ]);

  Future<void> _ahead(PhotoFile file) async {
    final round = _round;
    await _turn(_later);
    final asked = _made.containsKey(file.stamp);
    if (round != _round || asked) {
      _finished();
      return;
    }
    await (_made[file.stamp] = _work(file));
  }

  Future<String?> _make(PhotoFile file, List<Completer<void>> queue) async {
    final round = _round;
    await _turn(queue);
    if (round != _round) {
      _finished();
      return null;
    }
    return _work(file);
  }

  Future<void> _turn(List<Completer<void>> queue) async {
    if (_running < parallel && !_paused) {
      _running++;
      return;
    }
    final turn = Completer<void>();
    queue.add(turn);
    await turn.future;
  }

  void _finished() {
    _running--;
    _next();
  }

  void _next() {
    while (_running < parallel) {
      final Completer<void> turn;
      if (_paused) return;
      if (_soon.isNotEmpty) {
        turn = _soon.removeLast();
      } else if (_later.isNotEmpty) {
        turn = _later.removeAt(0);
      } else {
        return;
      }
      _running++;
      turn.complete();
    }
  }

  /// Only [parallel] at a time come this far, so none may wait behind the
  /// reading of the whole folder: the screen would wait with it.
  Future<String?> _work(PhotoFile file) async {
    const when = ReadWhen.soon;
    final round = _round;
    final path = cache.pathFor(file, kThumbSide);
    String? result;
    try {
      if (await cache.has(path)) {
        result = path;
      } else {
        final info = await reader.info(file, when: when);
        final bytes = await reader.picture(file, minSide: kThumbSide, when: when);
        if (bytes != null && bytes.isNotEmpty) {
          final inner = info.atLeast(kThumbSide);
          if (inner != null && inner.longSide <= _keepAsIs) {
            await cache.put(path, bytes);
          } else {
            final image = await decodePhoto(bytes, kThumbSide);
            try {
              final png = await image.toByteData(format: ui.ImageByteFormat.png);
              await cache.put(path, png!.buffer.asUint8List());
            } finally {
              image.dispose();
            }
          }
          result = path;
        }
      }
    } on FileSystemException {
      // No room for the small picture: the grid shows the photo itself.
      result = file.kind == PhotoKind.jpeg ? file.path : null;
    } catch (_) {
      // A file that cannot be shown.
    } finally {
      _finished();
    }
    if (round != _round) return null;
    return _done[file.stamp] = result;
  }

  /// Another folder: forgets everything and what still waits.
  void clear() {
    _round++;
    _made.clear();
    _done.clear();
    for (final t in [..._soon, ..._later]) {
      _running++; // Each gives its turn back at once.
      t.complete();
    }
    _soon.clear();
    _later.clear();
  }
}

/// What to say about a file that cannot be shown as it should; null when
/// all is well.
String? problemText(PhotoFile file, PhotoInfo info) => switch (info.problem) {
      null => null,
      PhotoProblem.missing => 'This file is not there any more.',
      PhotoProblem.empty => 'This file is empty (0 bytes).',
      PhotoProblem.notAPhoto => file.kind == PhotoKind.raw
          ? 'This is not a Nikon RAW file, whatever its name says.'
          : 'This is not a JPEG photo, whatever its name says.',
      PhotoProblem.cutOff => 'This file is cut off: its end is missing. '
          'Copy it from the card again if you can.',
      PhotoProblem.noPicture => 'This RAW file has no picture inside that '
          'can be shown yet.',
      PhotoProblem.smallPicture => 'This RAW file has only a small picture '
          'inside (${info.best!.width} × ${info.best!.height}), so sharpness '
          'cannot be judged here.',
    };
