// The photo library for a program without a screen (the Claude helper):
// finds photos and their marks, changes them as one undo step, and draws
// and saves them. Only photos in folders the user opened on the Photos page
// themselves; the photos are opened for reading only. Pure Dart.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../core/photos/photo_area.dart';
import '../../core/photos/photo_edit.dart';
import '../../core/photos/photo_library.dart';
import '../../core/photos/photo_marker.dart';
import '../../core/photos/photo_match.dart';
import '../../core/photos/photo_scan.dart';
import '../../core/photos/photo_store.dart';
import '../../core/storage/project_lock.dart';
import 'photo_engine.dart';
import 'photo_info.dart';

/// Said to the user as it is.
class PhotoDeskError implements Exception {
  const PhotoDeskError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// One photo with its marks.
class DeskPhoto {
  DeskPhoto(this.photo, this._desk);
  final Photo photo;
  final PhotoDesk _desk;

  PhotoRecord? get _record => switch (_desk._of[photo.id]) {
        null => null,
        final id => _desk.marker.record(id),
      };

  PhotoMarks get marks => _record?.marks ?? PhotoMarks.none;

  /// The edits of [file].
  PhotoEdit get edit => _record?.editsOn(photo) ?? PhotoEdit.none;

  /// It has edits, but they are for its other file, which is gone.
  bool get editsLeft => !marks.edit.isNone && edit.isNone;

  /// The file that is edited and saved.
  PhotoFile get file => marks.fileOf(photo);
}

class PhotoDesk {
  PhotoDesk._(this._store, this.marker, this.engine, this._lock);

  final PhotoStore _store;
  final PhotoMarker marker;
  final PhotoEngine engine;
  final AppProjectLock? _lock;

  /// Photo id -> record id, for the folders that were read.
  final Map<String, String> _of = {};
  final Map<String, List<Photo>> _folders = {};

  /// Opens the marks in [dir]. To change them ([write]) the Photos page must
  /// be closed: it keeps its own copy and would write over the changes.
  static Future<PhotoDesk> open(String dir, PhotoEngine engine,
      {required bool write, Future<bool> Function(int pid)? isAlive}) async {
    final store = PhotoStore(dir);
    if (!await store.file.exists()) {
      throw const PhotoDeskError('Nobody has used the Photos page of ClipForge '
          'on this computer yet. Open it in the app and choose a folder with '
          'photos first; only photos in folders opened there can be used here.');
    }
    if (!write) {
      try {
        final json = jsonDecode(await store.file.readAsString()) as Map;
        final version = json['photoSchemaVersion'];
        if (version is num && version > kPhotoSchemaVersion) {
          throw PhotoLibraryTooNew(version.toInt());
        }
        return PhotoDesk._(store,
            PhotoMarker(PhotoLibraryData.fromJson(json.cast())), engine, null);
      } on PhotoLibraryTooNew catch (e) {
        throw PhotoDeskError('$e');
      } catch (_) {
        throw const PhotoDeskError('The file with the photo marks cannot be '
            'read. Open the Photos page in ClipForge: it repairs it.');
      }
    }
    if ((await checkProjectLock(dir, isAlive: isAlive)).isHeld) {
      throw const PhotoDeskError('The Photos page is open in ClipForge, so '
          'nothing was changed. Ask the user to go back to the home screen of '
          'the app, then try again. (Looking at photos works meanwhile.)');
    }
    final lock = AppProjectLock(dir, app: 'Claude')..acquire();
    try {
      final loaded = await store.load();
      return PhotoDesk._(store, PhotoMarker(loaded.data), engine, lock);
    } on PhotoLibraryTooNew catch (e) {
      lock.release();
      throw PhotoDeskError('$e');
    } catch (_) {
      lock.release();
      rethrow;
    }
  }

  /// Writes what was changed.
  Future<void> save() => _store.save(marker.data);

  void close() => _lock?.release();

  /// The folder of the Photos page [dir] is in; null when it is in none.
  PhotoFolder? folderFor(String dir) =>
      marker.folders.where((f) => isInFolder(dir, f.path)).firstOrNull;

  /// The photos right in [dir], and with [inside] in the folders below it.
  List<DeskPhoto> folder(String dir, {bool inside = false}) {
    final at = p.normalize(dir);
    if (folderFor(at) == null) {
      throw PhotoDeskError('"$at" is not in a folder that was opened on the '
          'Photos page. For the privacy of the user only those can be used: '
          '${marker.folders.isEmpty ? 'there is none yet' : marker.folders.map((f) => '"${f.path}"').join(', ')}. '
          'The user can open another one there.');
    }
    final photos = _folders['$inside $at'] ??= _read(at, inside);
    return [for (final f in photos) DeskPhoto(f, this)];
  }

  List<Photo> _read(String dir, bool inside) {
    final List<Photo> photos;
    try {
      photos = scanPhotos(dir, subfolders: inside).photos;
    } on FileSystemException {
      throw PhotoDeskError('The folder "$dir" cannot be opened. It may have '
          'been moved, or its drive is not connected.');
    }
    var found = matchPhotos(photos, marker.records);
    if (found.unsure.isNotEmpty) {
      // Same names, other files: only their content tells.
      for (final photo in photos.where((f) => found.unsure.contains(f.id))) {
        for (final f in photo.files) {
          final i = readPhotoInfo(f.path, f.kind);
          f
            ..print = i.print
            ..taken = i.taken;
        }
      }
      found = matchPhotos(photos, marker.records);
    }
    _of.addAll(found.of);
    return photos;
  }

  /// The photo with this file, or with this file's name.
  DeskPhoto photo(String path) {
    if (!p.isAbsolute(path)) {
      throw PhotoDeskError('"$path" is not a full path. Take the path from '
          'list_photos.');
    }
    final key = folderKey(path);
    final all = folder(p.dirname(path));
    final it = all
        .where((f) => f.photo.files.any((x) => folderKey(x.path) == key))
        .firstOrNull;
    if (it == null) {
      throw PhotoDeskError('There is no photo "$path" (JPEG or Nikon NEF).');
    }
    return it;
  }

  /// Changes the marks of [on] as one undo step. Returns how many changed.
  Future<int> change(List<DeskPhoto> on, String what,
      PhotoMarks Function(DeskPhoto, PhotoMarks) f) async {
    final changes = <String, PhotoMarks Function(PhotoMarks)>{};
    final place = <String, Photo>{};
    for (final d in on) {
      for (final x in d.photo.files) {
        if (x.print != null) continue;
        final i = readPhotoInfo(x.path, x.kind);
        x
          ..print = i.print
          ..taken = i.taken;
      }
      final id = marker.ensureRecord(d.photo, known: _of[d.photo.id]);
      _of[d.photo.id] = id;
      place[id] = d.photo;
      changes[id] = (m) => f(d, m);
    }
    final n = marker.changeEach(
        changes, on.length == 1 ? what : '$what (${on.length} photos)');
    marker.place(place);
    return n;
  }

  /// The size of [file] the right way up.
  Future<PhotoFrame> frameOf(PhotoFile file) async {
    if (file.kind == PhotoKind.raw) return engine.rawFrame(file);
    final i = readPhotoInfo(file.path, file.kind);
    if (i.width == 0 || i.height == 0) {
      throw PhotoEngineError('${file.name} cannot be read.');
    }
    final w = i.width.toDouble(), h = i.height.toDouble();
    return i.orientation >= 5 ? PhotoFrame(h, w) : PhotoFrame(w, h);
  }

  /// A small JPEG of [photo] with [edit]. A RAW that cannot be edited: the
  /// picture the camera put into it.
  Future<Uint8List> picture(DeskPhoto photo, PhotoEdit edit,
      {required int side}) async {
    final file = photo.file;
    try {
      return await engine.jpeg(file, edit, side: side, quality: 80);
    } on PhotoEngineError {
      if (file.kind != PhotoKind.raw) rethrow;
      final inside = readPicture(file.path, file.kind, readPhotoInfo(file.path, file.kind));
      if (inside == null) rethrow;
      final tmp = Directory.systemTemp.createTempSync('clipforge ');
      try {
        final f = File(p.join(tmp.path, 'photo.jpg'))..writeAsBytesSync(inside);
        return await engine.jpeg(
            PhotoFile(path: f.path, kind: PhotoKind.jpeg, size: inside.length, modifiedMs: 0),
            PhotoEdit.none, side: side, quality: 80);
      } finally {
        tmp.deleteSync(recursive: true);
      }
    }
  }

  /// [edit] turned so that [angle] degrees are straightened.
  static PhotoEdit straightened(PhotoEdit edit, double angle, PhotoFrame size) {
    final to = PhotoEdit.tidyAngle(angle);
    final f = size.turnedBy(edit.turns);
    return edit.withFrame(
        angle: to,
        crop: f.straightened(
            edit.fitted(size).crop ?? CropBox.all, edit.angle, to));
  }

  /// A box on the picture as it is shown, on the photo below it.
  static CropBox onPhoto(PhotoEdit edit, PhotoFrame size, CropBox box) {
    final m = PhotoMap(edit, size);
    final at = [
      for (final (x, y) in [
        (box.left, box.top), (box.right, box.top), //
        (box.left, box.bottom), (box.right, box.bottom),
      ])
        m.toPhoto(x, y),
    ];
    double most(Iterable<double> v, bool max) => v
        .reduce((a, b) => (a > b) == max ? a : b)
        .clamp(0.0, 1.0);
    return CropBox(
        most(at.map((a) => a.$1), false), most(at.map((a) => a.$2), false),
        most(at.map((a) => a.$1), true), most(at.map((a) => a.$2), true));
  }
}
