import 'package:uuid/uuid.dart';

import 'photo_library.dart';
import 'photo_scan.dart';

/// Undo steps that are kept, also over a restart.
const int kPhotoUndoSteps = 100;

/// Marks (photo × step) that all undo steps together may hold, so that
/// marking thousands of photos again and again cannot blow up the file.
/// The newest step is always kept.
const int kPhotoUndoMarks = 20000;

/// Recently opened folders that are remembered.
const int kPhotoRecentFolders = 12;

/// Holds the photo library and makes every change to it, with undo and
/// redo. Pure Dart, like ProjectEditor for videos.
class PhotoMarker {
  PhotoMarker(PhotoLibraryData data, {String Function()? newId})
      : _newId = newId ?? const Uuid().v4 {
    for (final r in data.records) {
      _records[r.id] = r;
    }
    _labels = data.labels;
    _albums = data.albums;
    _folders = data.folders;
    _undo.addAll(data.undo);
    _redo.addAll(data.redo);
  }

  final String Function() _newId;
  final Map<String, PhotoRecord> _records = {};
  late List<PhotoTag> _labels, _albums;
  late List<PhotoFolder> _folders;
  final List<PhotoStep> _undo = [], _redo = [];
  final List<void Function()> _listeners = [];

  /// Goes up with every change (the saver compares it).
  int get revision => _revision;
  int _revision = 0;

  void addListener(void Function() f) => _listeners.add(f);
  void removeListener(void Function() f) => _listeners.remove(f);
  void _changed() {
    _revision++;
    for (final f in [..._listeners]) {
      f();
    }
  }

  Iterable<PhotoRecord> get records => _records.values;
  PhotoRecord? record(String id) => _records[id];
  List<PhotoTag> get labels => _labels;
  List<PhotoTag> get albums => _albums;
  List<PhotoFolder> get folders => _folders;

  /// Every keyword in use, sorted.
  List<String> get keywords =>
      {for (final r in _records.values) ...r.marks.keywords}.toList()
        ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

  PhotoLibraryData get data {
    // A record without marks is only kept while an undo step needs it.
    final needed = {
      for (final s in [..._undo, ..._redo]) ...s.before.keys,
    };
    return PhotoLibraryData(
      records: [
        for (final r in _records.values)
          if (!r.marks.isEmpty || needed.contains(r.id)) r,
      ],
      labels: _labels,
      albums: _albums,
      folders: _folders,
      undo: [..._undo],
      redo: [..._redo],
    );
  }

  // Undo ----------------------------------------------------------------------

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  String? get undoName => _undo.lastOrNull?.name;
  String? get redoName => _redo.lastOrNull?.name;

  /// Takes the last change back; returns the record ids it touched.
  Set<String> undo() {
    if (_undo.isEmpty) return const {};
    final s = _undo.removeLast();
    _redo.add(s);
    _apply(s.before, s.labelsBefore, s.albumsBefore);
    return s.before.keys.toSet();
  }

  Set<String> redo() {
    if (_redo.isEmpty) return const {};
    final s = _redo.removeLast();
    _undo.add(s);
    _apply(s.after, s.labelsAfter, s.albumsAfter);
    return s.after.keys.toSet();
  }

  void _apply(Map<String, PhotoMarks> marks, List<PhotoTag>? labels,
      List<PhotoTag>? albums) {
    for (final e in marks.entries) {
      final r = _records[e.key];
      if (r != null) _records[e.key] = r.withMarks(e.value);
    }
    if (labels != null) _labels = labels;
    if (albums != null) _albums = albums;
    _changed();
  }

  void _step(PhotoStep s) {
    _undo.add(s);
    _redo.clear();
    var marks = 0;
    var keep = 0;
    for (final step in _undo.reversed) {
      marks += step.before.length;
      if (keep > 0 && (keep >= kPhotoUndoSteps || marks > kPhotoUndoMarks)) {
        break;
      }
      keep++;
    }
    _undo.removeRange(0, _undo.length - keep);
    _apply(s.after, s.labelsAfter, s.albumsAfter);
  }

  // Marks ---------------------------------------------------------------------

  /// The record id for [photo], made when the photo has none yet.
  String ensureRecord(Photo photo, {String? known}) {
    if (known != null && _records.containsKey(known)) return known;
    final id = _newId();
    _records[id] = PhotoRecord(
        id: id, dir: photo.dir, key: photo.key, files: photo.fileMarks);
    return id;
  }

  /// Changes the marks of the records [ids] as one undo step called [name].
  /// Returns how many changed (none: no step).
  int change(
          Iterable<String> ids, String name, PhotoMarks Function(PhotoMarks) f) =>
      changeEach({for (final id in ids) id: f}, name);

  /// The same with a change of its own for every record.
  int changeEach(
      Map<String, PhotoMarks Function(PhotoMarks)> changes, String name) {
    final before = <String, PhotoMarks>{}, after = <String, PhotoMarks>{};
    for (final MapEntry(key: id, value: f) in changes.entries) {
      final now = _records[id]?.marks;
      if (now == null) continue;
      final next = f(now);
      if (next == now) continue;
      before[id] = now;
      after[id] = next;
    }
    if (after.isEmpty) return 0;
    _step(PhotoStep(name: name, before: before, after: after));
    return after.length;
  }

  // Labels and albums ----------------------------------------------------------

  static String _clean(String name) =>
      name.trim().replaceAll(RegExp(r'\s+'), ' ');
  static PhotoTag? _named(List<PhotoTag> tags, String name) {
    final n = _clean(name).toLowerCase();
    return tags.where((t) => t.name.toLowerCase() == n).firstOrNull;
  }

  /// Adds a label; when one is already called that, returns that one.
  PhotoTag? addLabel(String name) => _add(name, album: false);
  PhotoTag? addAlbum(String name) => _add(name, album: true);

  PhotoTag? _add(String name, {required bool album}) {
    final clean = _clean(name);
    if (clean.isEmpty) return null;
    final list = album ? _albums : _labels;
    final there = _named(list, clean);
    if (there != null) return there;
    final tag = PhotoTag(_newId(), clean);
    _tags('New ${album ? 'album' : 'label'} "$clean"', [...list, tag],
        album: album);
    return tag;
  }

  void _tags(String name, List<PhotoTag> next,
          {required bool album,
          Map<String, PhotoMarks> before = const {},
          Map<String, PhotoMarks> after = const {}}) =>
      _step(PhotoStep(
        name: name,
        before: before,
        after: after,
        labelsBefore: album ? null : _labels,
        labelsAfter: album ? null : next,
        albumsBefore: album ? _albums : null,
        albumsAfter: album ? next : null,
      ));

  /// False when the name is empty or taken by another one.
  bool renameTag(String id, String name, {required bool album}) {
    final clean = _clean(name);
    final list = album ? _albums : _labels;
    final other = _named(list, clean);
    if (clean.isEmpty || (other != null && other.id != id)) return false;
    _tags('Renamed to "$clean"',
        [for (final t in list) t.id == id ? PhotoTag(id, clean) : t],
        album: album);
    return true;
  }

  /// Removes a label or album, also from every photo. No photo is touched.
  void removeTag(String id, {required bool album}) {
    final list = album ? _albums : _labels;
    final tag = list.where((t) => t.id == id).firstOrNull;
    if (tag == null) return;
    final before = <String, PhotoMarks>{}, after = <String, PhotoMarks>{};
    for (final r in _records.values) {
      final has = album ? r.marks.albums : r.marks.labels;
      if (!has.contains(id)) continue;
      before[r.id] = r.marks;
      final rest = {...has}..remove(id);
      after[r.id] =
          album ? r.marks.withAlbums(rest) : r.marks.withLabels(rest);
    }
    _tags('Removed ${album ? 'album' : 'label'} "${tag.name}"',
        [for (final t in list) if (t.id != id) t],
        album: album, before: before, after: after);
  }

  // Where photos are (no undo steps) --------------------------------------------

  void openedFolder(PhotoFolder folder) {
    final key = folderKey(folder.path);
    _folders = [
      folder,
      for (final f in _folders)
        if (folderKey(f.path) != key) f,
    ].take(kPhotoRecentFolders).toList();
    _changed();
  }

  /// Takes a folder off the list. Its marks stay.
  void forgetFolder(String path) {
    final key = folderKey(path);
    _folders = [
      for (final f in _folders)
        if (folderKey(f.path) != key) f,
    ];
    _changed();
  }

  /// Notes where the photos of [placed] (record id -> photo) are now and
  /// how to recognise them.
  void place(Map<String, Photo> placed) {
    var any = false;
    for (final e in placed.entries) {
      final r = _records[e.key];
      if (r == null) continue;
      final photo = e.value;
      final now = photo.fileMarks;
      final files = <PhotoKind, FileMark>{
        // A file that is gone (its RAW went to the Recycle Bin) stays
        // known: it may come back.
        ...r.files,
        for (final f in now.entries)
          f.key: f.value.print == null && _sameFile(r.files[f.key], f.value)
              ? r.files[f.key]!
              : f.value,
      };
      if (r.dir == photo.dir && r.key == photo.key && _sameMap(files, r.files)) {
        continue;
      }
      _records[e.key] = r.at(photo.dir, photo.key, files);
      any = true;
    }
    if (any) _changed();
  }

  static bool _sameFile(FileMark? a, FileMark b) =>
      a != null &&
      a.name == b.name &&
      a.size == b.size &&
      a.modifiedMs == b.modifiedMs;

  static bool _sameMap(
          Map<PhotoKind, FileMark> a, Map<PhotoKind, FileMark> b) =>
      a.length == b.length && a.keys.every((k) => a[k] == b[k]);
}
