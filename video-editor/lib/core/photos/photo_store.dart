// Saves the photo library: one file with its own version number,
//   <Documents>/ClipForge/photos/photos.json
// apart from the photos and apart from the video projects. Pure Dart.
//
// A crash cannot damage it: the new text is written to a file next to it,
// flushed to the disk, and only then takes the old file's place in one
// step. `photos-previous.json` is the file as it was when this run of the
// app opened it, in case the disk itself damages the newest one.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import '../perf_log.dart';
import 'photo_library.dart';
import 'photo_marker.dart';

/// The photo data was written by a newer ClipForge.
class PhotoLibraryTooNew implements Exception {
  const PhotoLibraryTooNew(this.version);
  final int version;
  @override
  String toString() => 'The photo marks were saved by a newer ClipForge '
      '(version $version of the file; this one knows $kPhotoSchemaVersion).';
}

/// What [PhotoStore.load] found.
class LoadedPhotos {
  const LoadedPhotos(this.data, {this.recovered = false, this.damagedFile});
  final PhotoLibraryData data;

  /// The newest file was damaged and the one before it was used.
  final bool recovered;

  /// Where the damaged file was put aside; null: nothing was damaged.
  final String? damagedFile;
}

class PhotoStore {
  PhotoStore(this.dir);

  static const String fileName = 'photos.json';
  static const String previousName = 'photos-previous.json';

  final String dir;
  int _counter = 0;
  bool _backedUp = false;

  File get file => File(p.join(dir, fileName));
  File get _previous => File(p.join(dir, previousName));

  /// Reads the library. A missing file is a fresh library. Throws
  /// [PhotoLibraryTooNew], or a [FileSystemException] when the file is
  /// there but cannot be read (it must then not be written over).
  Future<LoadedPhotos> load() async {
    await _removeLeftovers();
    String? damaged;
    if (await file.exists()) {
      final data = await _read(file);
      if (data != null) return LoadedPhotos(data);
      // Never written over: put aside, then the one before is used.
      final stamp = DateTime.now().millisecondsSinceEpoch;
      damaged = p.join(dir, 'photos-damaged-$stamp.json');
      await _swapIn(file, damaged);
      _backedUp = true; // Keep the older good one as it is.
    }
    if (await _previous.exists()) {
      final data = await _read(_previous);
      if (data != null) {
        return LoadedPhotos(data, recovered: true, damagedFile: damaged);
      }
    }
    return LoadedPhotos(PhotoLibraryData.fresh(), damagedFile: damaged);
  }

  /// The folders that were opened, the last one first: for the start page.
  /// Only looks; nothing is put in order or written.
  Future<List<PhotoFolder>> folders() async {
    try {
      final text = await file.readAsString();
      Object? read() => (jsonDecode(text) as Map)['folders'];
      final list =
          text.length > 200000 ? await Isolate.run(read) : read();
      return [
        for (final f in list as List? ?? const [])
          PhotoFolder.fromJson((f as Map).cast()),
      ];
    } catch (_) {
      return const [];
    }
  }

  /// Null when [f] is damaged.
  Future<PhotoLibraryData?> _read(File f) async {
    final bytes = await f.readAsBytes();
    try {
      final text = utf8.decode(bytes);
      final json = bytes.length > 200000
          ? await Isolate.run(() => jsonDecode(text))
          : jsonDecode(text);
      if (json is! Map) return null;
      final version = json['photoSchemaVersion'];
      if (version is num && version > kPhotoSchemaVersion) {
        throw PhotoLibraryTooNew(version.toInt());
      }
      return PhotoLibraryData.fromJson(json.cast());
    } on FormatException {
      return null;
    }
  }

  /// Writes [data]. Not to be called while another save runs (the
  /// [PhotoSaver] takes care of that).
  Future<void> save(PhotoLibraryData data) async {
    await Directory(dir).create(recursive: true);
    if (!_backedUp && await file.exists()) {
      await _write(_previous, await file.readAsBytes());
    }
    _backedUp = true;
    final big = data.records.length + data.undo.length * 20 > 500;
    await _write(file,
        big ? await _encodeInBackground(data) : _encode(data));
  }

  /// Removes the file of the time before: something in it has to go.
  Future<void> dropPrevious() async {
    if (await _previous.exists()) await _previous.delete();
  }

  Future<void> _write(File target, List<int> bytes) async {
    final tmp = File('${target.path}.${pid}_${_counter++}.tmp');
    try {
      await tmp.writeAsBytes(bytes, flush: true);
      await _swapIn(tmp, target.path);
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      rethrow;
    }
  }

  /// Windows refuses to replace a file while a virus scanner or OneDrive
  /// looks at it: try again for up to about a second.
  static Future<void> _swapIn(File from, String to) async {
    for (var wait = 20;; wait *= 2) {
      try {
        await from.rename(to);
        return;
      } on FileSystemException {
        if (wait > 700) rethrow;
        await Future<void>.delayed(Duration(milliseconds: wait));
      }
    }
  }

  /// Half-written files of a run that was stopped.
  Future<void> _removeLeftovers() async {
    try {
      await for (final e in Directory(dir).list(followLinks: false)) {
        final name = p.basename(e.path);
        if (e is File &&
            name.startsWith('photos') &&
            name.endsWith('.tmp') &&
            !name.contains('.${pid}_')) {
          await e.delete();
        }
      }
    } catch (_) {
      // No folder yet, or not ours to delete.
    }
  }
}

List<int> _encode(PhotoLibraryData data) =>
    utf8.encode(const JsonEncoder.withIndent(' ').convert(data.toJson()));

Future<List<int>> _encodeInBackground(PhotoLibraryData data) =>
    Isolate.run(() => _encode(data));

/// Saves a [PhotoMarker] a moment after every change (the Autosaver of the
/// video projects, for photos). Saves never overlap.
class PhotoSaver {
  PhotoSaver(this.marker, this.store,
      {this.debounce = const Duration(milliseconds: 400), this.onState})
      : _saved = marker.revision {
    marker.addListener(_onChanged);
  }

  final PhotoMarker marker;
  final PhotoStore store;
  final Duration debounce;

  /// Called when [lastError] changed.
  final void Function()? onState;

  /// Why the last save did not work; null when it did.
  Object? lastError;
  int _saved;
  Timer? _timer;

  /// Since when there are changes that are not saved.
  DateTime? _since;
  Future<void>? _running;
  bool _disposed = false;

  bool get hasPendingChanges => marker.revision != _saved;

  void _onChanged() {
    _timer?.cancel();
    // Somebody who marks photo after photo without a pause: saved on the way.
    final waits = (_since ??= DateTime.now());
    final long = DateTime.now().difference(waits) > debounce * 5;
    _timer = Timer(long ? Duration.zero : debounce, _drain);
  }

  Future<void> _drain() =>
      _running ??= _run().whenComplete(() => _running = null);

  Future<void> _run() async {
    while (hasPendingChanges) {
      final revision = marker.revision;
      _since = null;
      final done = PerfLog.instance.span('save photo marks');
      final before = lastError;
      try {
        await store.save(marker.data);
        _saved = revision;
        lastError = null;
        done();
      } catch (e) {
        lastError = e;
        done('failed (${e.runtimeType})');
      }
      if ((before == null) != (lastError == null)) onState?.call();
      if (lastError != null) return;
    }
  }

  /// Writes what is not saved yet and waits for it. Never throws; see
  /// [lastError].
  Future<void> flush() async {
    _timer?.cancel();
    await _running;
    await _drain();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    marker.removeListener(_onChanged);
    _timer?.cancel();
    if (hasPendingChanges) unawaited(_drain());
  }
}
