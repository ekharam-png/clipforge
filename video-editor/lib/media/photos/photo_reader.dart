// Reads photo files on isolates of its own, never on the screen's thread.
// Pure Dart.

import 'dart:async';
import 'dart:collection';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../core/photos/photo_library.dart';
import '../../core/photos/photo_scan.dart';
import 'photo_info.dart';

/// How soon something is needed.
enum ReadWhen {
  /// The user looks at it now. Newest first.
  now,

  /// Small pictures on the screen. Newest first.
  soon,

  /// The rest of the folder, in order, when nothing else waits.
  later,
}

class PhotoReader {
  PhotoReader({int? workers})
      : _count = workers ?? 2;

  final int _count;
  final List<_Worker> _workers = [];
  final Map<ReadWhen, Queue<_Job>> _waiting = {
    for (final w in ReadWhen.values) w: Queue(),
  };
  final Map<String, Future<PhotoInfo>> _infos = {};
  bool _closed = false;

  /// Paused: only what the user looks at is read (BackgroundWork).
  bool _paused = false;
  bool get busy =>
      _waiting[ReadWhen.soon]!.isNotEmpty || _waiting[ReadWhen.later]!.isNotEmpty;
  void pause() => _paused = true;
  void resume() {
    _paused = false;
    _next();
  }

  /// Lists a folder on its own isolate (see [scanPhotos]).
  Future<PhotoScan> scan(String root, {bool subfolders = false}) =>
      Isolate.run(() => scanPhotos(root, subfolders: subfolders));

  /// What is in [file]; read once.
  Future<PhotoInfo> info(PhotoFile file, {ReadWhen when = ReadWhen.now}) =>
      _infos[file.stamp] ??= _ask<PhotoInfo>([file.path, file.kind, null, 0], when)
          .then((info) {
        file
          ..print = info.print
          ..taken = info.taken;
        if (info.problem == PhotoProblem.missing) _infos.remove(file.stamp);
        return info;
      });

  /// The JPEG to show for [file] (see [readPicture]); null when it has none.
  Future<Uint8List?> picture(PhotoFile file,
      {int? minSide, ReadWhen when = ReadWhen.now}) async {
    final i = await info(file, when: when);
    final data = await _ask<TransferableTypedData?>(
        [file.path, file.kind, i, minSide ?? 0], when);
    return data?.materialize().asUint8List();
  }

  /// Forgets what was read and drops what still waits (another folder).
  void clear() {
    _infos.clear();
    for (final q in _waiting.values) {
      for (final j in q) {
        j.done.completeError(const PhotoReadCancelled());
      }
      q.clear();
    }
  }

  void close() {
    _closed = true;
    clear();
    for (final w in _workers) {
      w.close();
    }
    _workers.clear();
  }

  Future<T> _ask<T>(List<Object?> what, ReadWhen when) {
    if (_closed) return Future.error(const PhotoReadCancelled());
    final job = _Job(what);
    final q = _waiting[when]!;
    when == ReadWhen.later ? q.addLast(job) : q.addFirst(job);
    _next();
    return job.done.future.then((v) => v as T);
  }

  _Job? _take() {
    for (final when in ReadWhen.values) {
      if (_paused && when != ReadWhen.now) return null;
      final q = _waiting[when]!;
      if (q.isNotEmpty) return q.removeFirst();
    }
    return null;
  }

  void _next() {
    if (_closed) return;
    var waiting = _waiting.values.fold(0, (n, q) => n + q.length);
    while (_workers.length < _count && waiting > 0) {
      waiting--;
      _workers.add(_Worker(_next));
    }
    for (final w in _workers) {
      if (w.busy) continue;
      final job = _take();
      if (job == null) return;
      w.run(job);
    }
  }
}

/// The folder was closed before the answer came.
class PhotoReadCancelled implements Exception {
  const PhotoReadCancelled();
  @override
  String toString() => 'not needed any more';
}

class _Job {
  _Job(this.what);
  final List<Object?> what;
  final Completer<Object?> done = Completer();
}

class _Worker {
  _Worker(this._idle) {
    _in.listen(_answer);
    Isolate.spawn(_main, _in.sendPort, debugName: 'photo reader')
        .then((i) => _closed ? i.kill() : _isolate = i);
  }

  final void Function() _idle;
  final ReceivePort _in = ReceivePort();
  Isolate? _isolate;
  SendPort? _out;
  _Job? _job;
  bool _closed = false;

  bool get busy => _job != null;

  void run(_Job job) {
    _job = job;
    _out?.send(job.what);
  }

  void _answer(Object? message) {
    if (message is SendPort) {
      _out = message;
      if (_job != null) message.send(_job!.what);
      return;
    }
    final job = _job;
    _job = null;
    if (job != null && !job.done.isCompleted) {
      final (ok, value) = message as (bool, Object?);
      ok ? job.done.complete(value) : job.done.completeError(StateError('$value'));
    }
    if (!_closed) _idle();
  }

  void close() {
    _closed = true;
    _in.close();
    _isolate?.kill();
    final job = _job;
    if (job != null && !job.done.isCompleted) {
      job.done.completeError(const PhotoReadCancelled());
    }
  }

  static void _main(SendPort out) {
    final inbox = ReceivePort();
    out.send(inbox.sendPort);
    inbox.listen((m) {
      try {
        final [path as String, kind as PhotoKind, info as PhotoInfo?, side as int] =
            m as List<Object?>;
        if (info == null) {
          out.send((true, readPhotoInfo(path, kind)));
        } else {
          final bytes =
              readPicture(path, kind, info, minSide: side == 0 ? null : side);
          out.send((
            true,
            bytes == null ? null : TransferableTypedData.fromList([bytes])
          ));
        }
      } catch (e) {
        out.send((false, '${e.runtimeType}'));
      }
    });
  }
}

/// The size a [w] x [h] picture gets so that its long side is [side] at
/// most; never bigger than it is.
(int, int) fitSide(int w, int h, int side) {
  final long = math.max(w, h);
  if (side <= 0 || long <= side) return (w, h);
  return (math.max(1, w * side ~/ long), math.max(1, h * side ~/ long));
}
