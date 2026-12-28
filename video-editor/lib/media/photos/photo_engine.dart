// Draws edited photos: LightCraft behind native/photo_engine. The engine
// gets the bytes of a photo and gives pictures back; it never opens or
// writes a file. Everything runs on an isolate of its own, one thing after
// the other: a large photo takes a lot of memory. Pure Dart.

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../../core/photos/face_match.dart';
import '../../core/photos/photo_area.dart';
import '../../core/photos/photo_edit.dart';
import '../../core/photos/photo_scan.dart';

/// Only this part of the picture, in its pixels.
typedef PictureWindow = ({int x, int y, int width, int height});

/// A drawn picture: [width] x [height], four bytes each (RGBA).
class DrawnPhoto {
  const DrawnPhoto(this.width, this.height, this.pixels);
  final int width, height;
  final Uint8List pixels;
}

/// The photo cannot be edited or saved; [message] is for the user's eyes
/// only when nothing better can be said.
class PhotoEngineError implements Exception {
  const PhotoEngineError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The user's name for the corner of a saved copy: how much of each pixel
/// the letters cover (0 to 255), row by row.
class PhotoMark {
  const PhotoMark(this.cover, this.width, this.height);
  final Uint8List cover;
  final int width, height;
}

class PhotoEngine {
  /// The newest way of drawing (PhotoEdit.look); 0: this build has no
  /// engine, so nothing can be edited.
  static final int look = () {
    try {
      return _lib.look();
    } catch (_) {
      return 0;
    }
  }();
  static bool get available => look != 0;

  /// The Claude helper is not the app: it finds the engine as a file.
  /// Before anything else is asked.
  static void useLibrary(String path) {
    _lib = _Functions.of(DynamicLibrary.open(path));
    _library = path;
  }

  static String? _library;

  /// [files] of one scene, darker and brighter ones, as one photo (HDR) to
  /// draw and to save; it is made when it is first asked for. All RAW or all
  /// JPEG, 2 to [mostTogether].
  static PhotoFile together(List<PhotoFile> files) => PhotoFile(
      // (no path has a zero character in it)
      path: [_hdr, for (final f in files) f.path].join('\x00'),
      kind: files.first.kind,
      size: files.fold(0, (sum, f) => sum + f.size),
      modifiedMs: files.fold(0, (sum, f) => sum + f.modifiedMs));
  static const _hdr = 'HDR';
  static const mostTogether = 9;

  /// Draws [file] with [edit] so that it fits in [width] x [height].
  /// [side]: how much of the file is used, in pixels of its long side (0:
  /// all of them). [whole]: without crop and straightening. [show]: the
  /// number of an area to paint red.
  Future<DrawnPhoto> draw(PhotoFile file, PhotoEdit edit,
          {required int side,
          required int width,
          required int height,
          PictureWindow? window,
          bool whole = false,
          int show = 0}) async {
    final (int w, int h, TransferableTypedData data) = await _ask((
      file: file.path, stamp: file.stamp, edit: edit, side: side, //
      width: width, height: height, window: window, whole: whole, show: show,
    ));
    return DrawnPhoto(w, h, data.materialize().asUint8List());
  }

  /// [file] with [edit] as a new JPEG, its long side at most [side] (0:
  /// every pixel), with [mark] in the corner.
  Future<Uint8List> jpeg(PhotoFile file, PhotoEdit edit,
      {required int side, required int quality, PhotoMark? mark}) async {
    final TransferableTypedData data = await _ask((
      file: file.path, edit: edit, side: side, quality: quality, mark: mark, //
    ));
    return data.materialize().asUint8List();
  }

  /// The angle that makes [file] level; null when nothing in it tells.
  Future<double?> level(PhotoFile file, PhotoEdit edit) =>
      _ask((file: file.path, stamp: file.stamp, edit: edit));

  /// The sky, grass or snow in [file], or the thing inside [around], for
  /// PhotoArea.found; null when there is none.
  Future<String?> select(PhotoFile file,
          {AreaKind what = AreaKind.sky, CropBox? around}) =>
      _ask((file: file.path, stamp: file.stamp, what: what, around: around));

  /// A good place to cover the spot [index] of [edit] from, as a way from
  /// the spot; not the one it has now.
  Future<(double, double)?> cover(PhotoFile file, PhotoEdit edit, int index) =>
      _ask((file: file.path, stamp: file.stamp, edit: edit, spot: index));

  /// The faces in [jpeg], and what tells each from others. [model]: the file
  /// that does that (face_index.dart); it is opened once and kept.
  Future<List<FoundFace>> faces(Uint8List jpeg, {required String model}) async {
    final String json = await _ask(
        (faces: TransferableTypedData.fromList([jpeg]), model: model));
    return [
      for (final f in jsonDecode(json) as List)
        FoundFace(
            [for (final v in f['at'] as List) (v as num).toDouble()],
            FoundFace.pack([for (final v in f['who'] as List) (v as num).toDouble()])),
    ];
  }

  /// The size of a RAW [file] the right way up, as it is edited. Throws
  /// with the reason when this kind of RAW cannot be edited.
  Future<PhotoFrame> rawFrame(PhotoFile file) async {
    final (w, h) = await _ask<(int, int)>((rawSize: file.path));
    return PhotoFrame(w.toDouble(), h.toDouble());
  }

  /// Gives the memory of the photos it has open back; the next picture
  /// opens its photo again.
  Future<void> rest() async {
    if (_closed || _worker == null) return;
    try {
      await _ask<Object?>((rest: true));
    } on PhotoEngineError {
      // Closed meanwhile.
    }
  }

  // The isolate -----------------------------------------------------------------

  Future<SendPort>? _worker;
  Isolate? _isolate;
  final ReceivePort _exit = ReceivePort();
  final Set<Completer<Object?>> _waiting = {};
  bool _closed = false;

  Future<T> _ask<T>(Object what) async {
    if (_closed) throw const PhotoEngineError('closed');
    if (!available) {
      throw const PhotoEngineError('This build of ClipForge cannot edit photos.');
    }
    final out = await (_worker ??= _start());
    if (_closed) throw const PhotoEngineError('closed');
    final done = Completer<Object?>();
    final back = RawReceivePort((Object? m) {
      if (!done.isCompleted) done.complete(m);
    });
    _waiting.add(done);
    out.send((back.sendPort, what));
    try {
      final (ok, value) = await done.future as (bool, Object?);
      return ok ? value as T : throw PhotoEngineError('$value');
    } finally {
      back.close();
      _waiting.remove(done);
    }
  }

  Future<SendPort> _start() async {
    final ready = ReceivePort();
    _isolate = await Isolate.spawn(_main, (ready.sendPort, _library),
        debugName: 'photo engine', onExit: _exit.sendPort);
    final port = await ready.first as SendPort;
    if (_closed) port.send(null);
    return port;
  }

  /// Stops after what is being drawn right now; gives the memory back.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final w in [..._waiting]) {
      if (!w.isCompleted) w.complete((false, 'closed'));
    }
    final started = _worker;
    if (started != null) {
      (await started).send(null);
      if (_isolate != null) await _exit.first;
    }
    _exit.close();
  }

  static void _main((SendPort, String?) start) {
    final (ready, library) = start;
    if (library != null) useLibrary(library);
    final inbox = ReceivePort();
    ready.send(inbox.sendPort);
    final open = _OpenPhotos();
    inbox.listen((m) {
      if (m == null) {
        open
          ..clear()
          ..closeFaces();
        inbox.close();
        return;
      }
      final (SendPort back, Object what) = m as (SendPort, Object);
      try {
        back.send((true, open.answer(what)));
      } on PhotoEngineError catch (e) {
        back.send((false, e.message));
      } on FileSystemException {
        back.send((false, 'This file is not there any more.'));
      } catch (e) {
        back.send((false, 'This photo cannot be edited (${e.runtimeType}).'));
      }
    });
  }
}

/// The photos the isolate holds decoded, the newest last.
class _OpenPhotos {
  final Map<(String, int), _Open> _open = {};

  /// Ready to look for faces, with this model.
  Pointer<Void> _faces = nullptr;
  String? _model;

  void closeFaces() {
    if (_faces != nullptr) _lib.closeFaces(_faces);
    _faces = nullptr;
    _model = null;
  }

  String _findFaces(Uint8List jpeg, String model) => using((a) {
        final out = a<_Bytes>();
        if (_model != model) {
          closeFaces();
          final path = utf8.encode(model);
          final at = a<Uint8>(path.length + 1)
            ..asTypedList(path.length).setAll(0, path);
          _faces = _lib.openFaces(at, path.length, out);
          if (_faces == nullptr) {
            throw PhotoEngineError(utf8.decode(_take(out), allowMalformed: true));
          }
          _model = model;
        }
        final data = a<Uint8>(jpeg.length + 1)
          ..asTypedList(jpeg.length).setAll(0, jpeg);
        final ok = _lib.faces(_faces, data, jpeg.length, out);
        final text = utf8.decode(_take(out), allowMalformed: true);
        return ok == 0 ? throw PhotoEngineError(text) : text;
      }, malloc);

  Object? answer(Object what) {
    switch (what) {
      case (rest: true):
        clear();
        return null;
      case (faces: TransferableTypedData jpeg, model: String model):
        return _findFaces(jpeg.materialize().asUint8List(), model);
      case (rawSize: String path):
        return _Open.data(path, (data, n) => using((a) {
              final size = a<Uint32>(2);
              final out = a<_Bytes>();
              if (_lib.rawSize(data, n, size, out) == 0) {
                throw PhotoEngineError(utf8.decode(_take(out), allowMalformed: true));
              }
              return (size[0], size[1]);
            }));
      case (
          file: String path, stamp: String stamp, edit: PhotoEdit edit,
          side: int side, width: int width, height: int height,
          window: PictureWindow? window, whole: bool whole, show: int show,
        ):
        final p = _get(path, stamp, side);
        return using((a) {
          final how = a<_Draw>()
            ..ref.width = width
            ..ref.height = height
            ..ref.whole = whole ? 1 : 0
            ..ref.show = show;
          if (window != null) {
            how.ref
              ..windowX = window.x
              ..windowY = window.y
              ..windowW = window.width
              ..windowH = window.height;
          }
          final (json, n) = _json(a, edit, p);
          final out = a<_Bytes>();
          final ok = _lib.draw(p.photo, json, n, how, out);
          final data = _take(out);
          if (ok == 0) throw PhotoEngineError(utf8.decode(data, allowMalformed: true));
          return (out.ref.width, out.ref.height,
              TransferableTypedData.fromList([data]));
        });
      case (file: String path, edit: PhotoEdit edit, side: int side, quality: int quality, mark: PhotoMark? mark):
        // A saved photo is used once, and may need all the memory.
        clear();
        final p = _Open.read(path, _sideToRead(edit, side));
        try {
          return using((a) {
            final (json, n) = _json(a, edit, p);
            final out = a<_Bytes>();
            final int ok;
            if (mark == null) {
              ok = _lib.save(p.photo, json, n, side, quality, out);
            } else {
              final cover = a<Uint8>(mark.cover.length)
                ..asTypedList(mark.cover.length).setAll(0, mark.cover);
              ok = _lib.saveMarked(p.photo, json, n, side, quality, cover,
                  mark.width, mark.height, out);
            }
            final data = _take(out);
            if (ok == 0) throw PhotoEngineError(utf8.decode(data, allowMalformed: true));
            return TransferableTypedData.fromList([data]);
          });
        } finally {
          p.close();
        }
      case (file: String path, stamp: String stamp, edit: PhotoEdit edit):
        final p = _get(path, stamp, 1600);
        return using((a) {
          final (json, n) = _json(a, edit, p);
          final angle = _lib.level(p.photo, json, n);
          return angle.isFinite ? angle : null;
        });
      case (file: String path, stamp: String stamp, what: AreaKind what, around: CropBox? around):
        final p = _get(path, stamp, 1600);
        return using((a) {
          Pointer<Double> box = nullptr;
          if (around != null) {
            box = a<Double>(4)..asTypedList(4).setAll(0, around.toJson());
          }
          final out = a<_Bytes>();
          final ok = _lib.select(
              p.photo,
              switch (what) {
                _ when around != null => 1,
                AreaKind.grass => 2,
                AreaKind.snow => 3,
                _ => 0,
              },
              box,
              out);
          final text = utf8.decode(_take(out), allowMalformed: true);
          if (ok == 0) throw PhotoEngineError(text);
          return text.isEmpty ? null : text;
        });
      case (file: String path, stamp: String stamp, edit: PhotoEdit edit, spot: int spot):
        final p = _get(path, stamp, 1600);
        return using((a) {
          final (json, n) = _json(a, edit, p);
          final way = a<Double>(2);
          return _lib.cover(p.photo, json, n, spot, way) == 0
              ? null
              : (way[0], way[1]);
        });
    }
    throw ArgumentError();
  }

  /// A small JPEG of a small part needs more of the file. Twice the pixels
  /// that are needed keep it sharp.
  static int _sideToRead(PhotoEdit edit, int side) {
    if (side == 0) return 0;
    final c = edit.crop ?? CropBox.all;
    final part = c.width < c.height ? c.width : c.height;
    return (side * 2 / part).ceil();
  }

  (Pointer<Uint8>, int) _json(Allocator a, PhotoEdit edit, _Open p) {
    final bytes = utf8.encode(jsonEncode(edit.fitted(p.size).toJson()));
    return (a<Uint8>(bytes.length)..asTypedList(bytes.length).setAll(0, bytes),
        bytes.length);
  }

  _Open _get(String path, String stamp, int side) {
    final key = (stamp, side);
    final known = _open.remove(key);
    if (known != null) return _open[key] = known;
    // One photo in every pixel, and two smaller ones.
    while (_open.length > 2) {
      _open.remove(_open.keys.first)!.close();
    }
    if (side == 0) {
      for (final k in [..._open.keys.where((k) => k.$2 == 0)]) {
        _open.remove(k)!.close();
      }
    }
    return _open[key] = _Open.read(path, side);
  }

  void clear() {
    for (final p in _open.values) {
      p.close();
    }
    _open.clear();
  }
}

class _Open {
  _Open(this.photo, this.size);
  final Pointer<Void> photo;

  /// Of the file, the right way up.
  final PhotoFrame size;
  void close() => _lib.close(photo);

  /// The bytes of a file, as the engine takes them.
  static T data<T>(String path, T Function(Pointer<Uint8> data, int length) use) {
    // Reading, and nothing else.
    final bytes = File(path).readAsBytesSync();
    final data = malloc<Uint8>(bytes.length + 1);
    try {
      data.asTypedList(bytes.length).setAll(0, bytes);
      return use(data, bytes.length);
    } finally {
      malloc.free(data);
    }
  }

  static _Open read(String path, int side) {
    final paths = path.split('\x00');
    if (paths.length > 1) return _together(paths.sublist(1), side);
    return data(path, (data, n) =>
        _made((size, out) => _lib.openPhoto(data, n, side, size, out)));
  }

  static _Open _together(List<String> paths, int side) => using((a) {
        final files = a<Pointer<Uint8>>(paths.length);
        final lengths = a<Size>(paths.length);
        for (final (i, path) in paths.indexed) {
          final bytes = File(path).readAsBytesSync();
          files[i] = a<Uint8>(bytes.length + 1)
            ..asTypedList(bytes.length).setAll(0, bytes);
          lengths[i] = bytes.length;
        }
        return _made((size, out) =>
            _lib.hdr(files, lengths, paths.length, side, size, out));
      }, malloc);

  static _Open _made(
          Pointer<Void> Function(Pointer<Uint32> size, Pointer<_Bytes> out) make) =>
      using((a) {
        final size = a<Uint32>(2);
        final out = a<_Bytes>();
        final photo = make(size, out);
        if (photo == nullptr) {
          throw PhotoEngineError(utf8.decode(_take(out), allowMalformed: true));
        }
        return _Open(
            photo, PhotoFrame(size[0].toDouble(), size[1].toDouble()));
      });
}

Uint8List _take(Pointer<_Bytes> b) {
  if (b.ref.data == nullptr) return Uint8List(0);
  final copy = Uint8List.fromList(b.ref.data.asTypedList(b.ref.length));
  _lib.free(b);
  return copy;
}

// The C interface (native/photo_engine/src/lib.rs) ------------------------------

/// The functions of the engine; every isolate has its own.
_Functions _lib = const _Functions(_look, _rawSize, _openPhoto, _hdr, _close, _draw,
    _save, _saveMarked, _level, _select, _cover, _openFaces, _closeFaces, _faces, _free);

class _Functions {
  const _Functions(this.look, this.rawSize, this.openPhoto, this.hdr, this.close,
      this.draw, this.save, this.saveMarked, this.level, this.select, this.cover, this.openFaces, this.closeFaces, this.faces, this.free);

  _Functions.of(DynamicLibrary l)
      : look = l.lookupFunction<Uint32 Function(), int Function()>('pe_look'),
        rawSize = l.lookupFunction<
            Int32 Function(Pointer<Uint8>, Size, Pointer<Uint32>, Pointer<_Bytes>),
            int Function(Pointer<Uint8>, int, Pointer<Uint32>, Pointer<_Bytes>)>('pe_raw_size'),
        openPhoto = l.lookupFunction<
            Pointer<Void> Function(Pointer<Uint8>, Size, Uint32, Pointer<Uint32>, Pointer<_Bytes>),
            Pointer<Void> Function(Pointer<Uint8>, int, int, Pointer<Uint32>, Pointer<_Bytes>)>('pe_open'),
        hdr = l.lookupFunction<
            Pointer<Void> Function(Pointer<Pointer<Uint8>>, Pointer<Size>, Size, Uint32, Pointer<Uint32>, Pointer<_Bytes>),
            Pointer<Void> Function(Pointer<Pointer<Uint8>>, Pointer<Size>, int, int, Pointer<Uint32>, Pointer<_Bytes>)>('pe_hdr'),
        close = l.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('pe_close'),
        draw = l.lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<Uint8>, Size, Pointer<_Draw>, Pointer<_Bytes>),
            int Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<_Draw>, Pointer<_Bytes>)>('pe_draw'),
        save = l.lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<Uint8>, Size, Uint32, Uint8, Pointer<_Bytes>),
            int Function(Pointer<Void>, Pointer<Uint8>, int, int, int, Pointer<_Bytes>)>('pe_save'),
        saveMarked = l.lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<Uint8>, Size, Uint32, Uint8, Pointer<Uint8>, Uint32, Uint32, Pointer<_Bytes>),
            int Function(Pointer<Void>, Pointer<Uint8>, int, int, int, Pointer<Uint8>, int, int, Pointer<_Bytes>)>('pe_save_marked'),
        level = l.lookupFunction<Double Function(Pointer<Void>, Pointer<Uint8>, Size),
            double Function(Pointer<Void>, Pointer<Uint8>, int)>('pe_level'),
        select = l.lookupFunction<
            Int32 Function(Pointer<Void>, Uint32, Pointer<Double>, Pointer<_Bytes>),
            int Function(Pointer<Void>, int, Pointer<Double>, Pointer<_Bytes>)>('pe_select'),
        cover = l.lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<Uint8>, Size, Uint32, Pointer<Double>),
            int Function(Pointer<Void>, Pointer<Uint8>, int, int, Pointer<Double>)>('pe_cover'),
        openFaces = l.lookupFunction<
            Pointer<Void> Function(Pointer<Uint8>, Size, Pointer<_Bytes>),
            Pointer<Void> Function(Pointer<Uint8>, int, Pointer<_Bytes>)>('pe_faces_open'),
        closeFaces = l.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('pe_faces_close'),
        faces = l.lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<Uint8>, Size, Pointer<_Bytes>),
            int Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<_Bytes>)>('pe_faces'),
        free = l.lookupFunction<Void Function(Pointer<_Bytes>), void Function(Pointer<_Bytes>)>('pe_free');

  final int Function() look;
  final int Function(Pointer<Uint8>, int, Pointer<Uint32>, Pointer<_Bytes>) rawSize;
  final Pointer<Void> Function(Pointer<Uint8>, int, int, Pointer<Uint32>, Pointer<_Bytes>) openPhoto;
  final Pointer<Void> Function(Pointer<Pointer<Uint8>>, Pointer<Size>, int, int, Pointer<Uint32>, Pointer<_Bytes>) hdr;
  final void Function(Pointer<Void>) close;
  final int Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<_Draw>, Pointer<_Bytes>) draw;
  final int Function(Pointer<Void>, Pointer<Uint8>, int, int, int, Pointer<_Bytes>) save;
  final int Function(Pointer<Void>, Pointer<Uint8>, int, int, int, Pointer<Uint8>, int, int, Pointer<_Bytes>) saveMarked;
  final double Function(Pointer<Void>, Pointer<Uint8>, int) level;
  final int Function(Pointer<Void>, int, Pointer<Double>, Pointer<_Bytes>) select;
  final int Function(Pointer<Void>, Pointer<Uint8>, int, int, Pointer<Double>) cover;
  final Pointer<Void> Function(Pointer<Uint8>, int, Pointer<_Bytes>) openFaces;
  final void Function(Pointer<Void>) closeFaces;
  final int Function(Pointer<Void>, Pointer<Uint8>, int, Pointer<_Bytes>) faces;
  final void Function(Pointer<_Bytes>) free;
}

const _asset = 'package:clipforge/photo_engine';

final class _Bytes extends Struct {
  external Pointer<Uint8> data;
  @Size()
  external int length;
  @Uint32()
  external int width;
  @Uint32()
  external int height;
}

final class _Draw extends Struct {
  @Uint32()
  external int width;
  @Uint32()
  external int height;
  @Uint32()
  external int windowX;
  @Uint32()
  external int windowY;
  @Uint32()
  external int windowW;
  @Uint32()
  external int windowH;
  @Uint32()
  external int whole;
  @Uint32()
  external int show;
}

@Native<Uint32 Function()>(symbol: 'pe_look', assetId: _asset)
external int _look();

@Native<Int32 Function(Pointer<Uint8>, Size, Pointer<Uint32>, Pointer<_Bytes>)>(
    symbol: 'pe_raw_size', assetId: _asset)
external int _rawSize(Pointer<Uint8> data, int length, Pointer<Uint32> size,
    Pointer<_Bytes> out);

@Native<Pointer<Void> Function(Pointer<Uint8>, Size, Uint32, Pointer<Uint32>, Pointer<_Bytes>)>(
    symbol: 'pe_open', assetId: _asset)
external Pointer<Void> _openPhoto(Pointer<Uint8> data, int length, int side,
    Pointer<Uint32> size, Pointer<_Bytes> out);

@Native<Pointer<Void> Function(Pointer<Pointer<Uint8>>, Pointer<Size>, Size, Uint32, Pointer<Uint32>, Pointer<_Bytes>)>(
    symbol: 'pe_hdr', assetId: _asset)
external Pointer<Void> _hdr(Pointer<Pointer<Uint8>> data, Pointer<Size> lengths,
    int count, int side, Pointer<Uint32> size, Pointer<_Bytes> out);

@Native<Void Function(Pointer<Void>)>(symbol: 'pe_close', assetId: _asset)
external void _close(Pointer<Void> photo);

@Native<Int32 Function(Pointer<Void>, Pointer<Uint8>, Size, Pointer<_Draw>, Pointer<_Bytes>)>(
    symbol: 'pe_draw', assetId: _asset)
external int _draw(Pointer<Void> photo, Pointer<Uint8> json, int length,
    Pointer<_Draw> how, Pointer<_Bytes> out);

@Native<Int32 Function(Pointer<Void>, Pointer<Uint8>, Size, Uint32, Uint8, Pointer<_Bytes>)>(
    symbol: 'pe_save', assetId: _asset)
external int _save(Pointer<Void> photo, Pointer<Uint8> json, int length,
    int side, int quality, Pointer<_Bytes> out);

@Native<Int32 Function(Pointer<Void>, Pointer<Uint8>, Size, Uint32, Uint8, Pointer<Uint8>, Uint32, Uint32, Pointer<_Bytes>)>(
    symbol: 'pe_save_marked', assetId: _asset)
external int _saveMarked(Pointer<Void> photo, Pointer<Uint8> json, int length,
    int side, int quality, Pointer<Uint8> cover, int markWidth, int markHeight,
    Pointer<_Bytes> out);

@Native<Double Function(Pointer<Void>, Pointer<Uint8>, Size)>(symbol: 'pe_level', assetId: _asset)
external double _level(Pointer<Void> photo, Pointer<Uint8> json, int length);

@Native<Int32 Function(Pointer<Void>, Uint32, Pointer<Double>, Pointer<_Bytes>)>(
    symbol: 'pe_select', assetId: _asset)
external int _select(Pointer<Void> photo, int what, Pointer<Double> around, Pointer<_Bytes> out);

@Native<Int32 Function(Pointer<Void>, Pointer<Uint8>, Size, Uint32, Pointer<Double>)>(
    symbol: 'pe_cover', assetId: _asset)
external int _cover(Pointer<Void> photo, Pointer<Uint8> json, int length,
    int spot, Pointer<Double> way);

@Native<Pointer<Void> Function(Pointer<Uint8>, Size, Pointer<_Bytes>)>(
    symbol: 'pe_faces_open', assetId: _asset)
external Pointer<Void> _openFaces(Pointer<Uint8> path, int length, Pointer<_Bytes> out);

@Native<Void Function(Pointer<Void>)>(symbol: 'pe_faces_close', assetId: _asset)
external void _closeFaces(Pointer<Void> faces);

@Native<Int32 Function(Pointer<Void>, Pointer<Uint8>, Size, Pointer<_Bytes>)>(
    symbol: 'pe_faces', assetId: _asset)
external int _faces(Pointer<Void> faces, Pointer<Uint8> data, int length, Pointer<_Bytes> out);

@Native<Void Function(Pointer<_Bytes>)>(symbol: 'pe_free', assetId: _asset)
external void _free(Pointer<_Bytes> bytes);
