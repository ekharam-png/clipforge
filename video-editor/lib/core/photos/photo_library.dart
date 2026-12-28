// What ClipForge remembers about photos: marks, edits, labels, albums and
// which folders were opened. Pure Dart.
//
// The photos themselves are never touched: everything here is kept in
// ClipForge's own data (photo_store.dart), apart from the photos.
//
// Two kinds of facts are kept apart on purpose:
// - [PhotoMarks]: what the user decided. Every change is an undo step.
// - where the photo is and how to recognise it ([PhotoRecord.dir], [key],
//   [files]). This follows the disk (a moved folder) and is NOT undone:
//   undoing a star must never point a photo back at an old folder.
//
// Room for later phases: every photo with marks has an [PhotoRecord.id]
// that never changes, so edits, faces and the like can refer to it; new
// fields then raise [kPhotoSchemaVersion].

import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as p;

import 'photo_scan.dart';
import 'photo_edit.dart';

/// The version of the photo data file. A file with a higher number is not
/// opened (and never written over). 2: edits ([PhotoMarks.edit]). 3: parts and spots in
/// them. 4: people ([PhotoMarks.faces]).
const int kPhotoSchemaVersion = 4;

/// The labels a new library starts with (the owner's choice).
const List<String> kFirstLabels = ['Facebook', 'Print', 'Check again'];

enum PhotoColor { red, yellow, green, blue, purple }

/// The two files a photo can have.
enum PhotoKind { raw, jpeg }

/// How a file is recognised again: by name, size and time at first, and by
/// its content ([print]) when it was moved or renamed.
class FileMark {
  const FileMark({
    required this.name,
    required this.size,
    required this.modifiedMs,
    this.print,
    this.taken,
  });

  final String name;
  final int size;
  final int modifiedMs;

  /// Fingerprint of the content (photo_reader.dart); null until read.
  final String? print;

  /// When the camera took it, as the camera wrote it; null when unknown.
  final String? taken;

  Map<String, Object?> toJson() => {
        'name': name,
        'size': size,
        'modified': modifiedMs,
        if (print != null) 'print': print,
        if (taken != null) 'taken': taken,
      };

  static FileMark fromJson(Map<String, Object?> j) => FileMark(
        name: j['name'] as String,
        size: (j['size'] as num).toInt(),
        modifiedMs: (j['modified'] as num).toInt(),
        print: j['print'] as String?,
        taken: j['taken'] as String?,
      );

  @override
  bool operator ==(Object other) =>
      other is FileMark &&
      other.name == name &&
      other.size == size &&
      other.modifiedMs == modifiedMs &&
      other.print == print &&
      other.taken == taken;

  @override
  int get hashCode => Object.hash(name, size, modifiedMs, print, taken);
}

/// What the user said about one face in a photo: who it is, or who not.
/// What the face looks like is not here (media/photos/face_index.dart).
class FaceName {
  const FaceName(this.at, this.person, {this.no = false});

  /// Left, top, right, bottom: 0..1 of the photo the right way up.
  final List<double> at;

  /// Id of a [PhotoTag] in the library's people.
  final String person;

  /// "This is not them."
  final bool no;

  /// True when [other] is the same place in the photo: more than half of
  /// both together is in both.
  bool isAt(List<double> other) {
    final w = math.min(at[2], other[2]) - math.max(at[0], other[0]);
    final h = math.min(at[3], other[3]) - math.max(at[1], other[1]);
    if (w <= 0 || h <= 0) return false;
    double area(List<double> b) => (b[2] - b[0]) * (b[3] - b[1]);
    return w * h * 2 > area(at) + area(other) - w * h;
  }

  Map<String, Object?> toJson() =>
      {'at': at, 'person': person, if (no) 'no': true};

  static FaceName fromJson(Map<String, Object?> j) => FaceName(
      [for (final v in j['at'] as List) (v as num).toDouble()],
      j['person'] as String,
      no: j['no'] == true);

  @override
  bool operator ==(Object other) =>
      other is FaceName &&
      other.person == person &&
      other.no == no &&
      other.at.join(' ') == at.join(' ');

  @override
  int get hashCode => Object.hash(person, no, at.first);
}

/// What the user decided about one photo. Immutable.
class PhotoMarks {
  const PhotoMarks({
    this.stars = 0,
    this.color,
    this.rejected = false,
    this.labels = const {},
    this.albums = const {},
    this.keywords = const {},
    this.editPick,
    this.edit = PhotoEdit.none,
    this.faces = const [],
  });

  static const PhotoMarks none = PhotoMarks();

  final int stars;
  final PhotoColor? color;
  final bool rejected;

  /// Ids of [PhotoTag]s in the library's labels.
  final Set<String> labels;

  /// Ids of [PhotoTag]s in the library's albums.
  final Set<String> albums;

  /// The words themselves.
  final Set<String> keywords;

  /// Which file of a pair to edit later; null: not chosen.
  final PhotoKind? editPick;

  /// The file of [photo] that is edited: the one picked, else the JPEG.
  PhotoFile fileOf(Photo photo) => editPick == PhotoKind.raw
      ? photo.raw ?? photo.main
      : photo.main;

  /// How the picked file is shown and saved; the file itself never changes.
  /// (The photo may have lost that file: [PhotoRecord.editsOn].)
  final PhotoEdit edit;

  final List<FaceName> faces;

  /// Ids of the people in the photo.
  Set<String> get people => {for (final f in faces) if (!f.no) f.person};

  bool get isEmpty =>
      stars == 0 &&
      color == null &&
      !rejected &&
      labels.isEmpty &&
      albums.isEmpty &&
      keywords.isEmpty &&
      editPick == null &&
      faces.isEmpty &&
      edit.isNone;

  PhotoMarks withStars(int v) => _copy(stars: v.clamp(0, 5));
  PhotoMarks withRejected(bool v) => _copy(rejected: v);
  PhotoMarks withLabels(Set<String> v) => _copy(labels: v);
  PhotoMarks withAlbums(Set<String> v) => _copy(albums: v);
  PhotoMarks withKeywords(Set<String> v) => _copy(keywords: v);
  PhotoMarks withColor(PhotoColor? v) => PhotoMarks(
      stars: stars, color: v, rejected: rejected, labels: labels,
      albums: albums, keywords: keywords, editPick: editPick, edit: edit,
      faces: faces);
  PhotoMarks withEditPick(PhotoKind? v) => PhotoMarks(
      stars: stars, color: color, rejected: rejected, labels: labels,
      albums: albums, keywords: keywords, editPick: v, edit: edit,
      faces: faces);
  PhotoMarks withEdit(PhotoEdit v) => _copy(edit: v);

  /// [v] as the edits of the [kind] file: noted, so that they never end up
  /// on the other file of a pair when this one is gone.
  PhotoMarks withEditOf(PhotoKind kind, PhotoEdit v) =>
      v.isNone ? withEdit(v) : withEdit(v).withEditPick(kind);
  PhotoMarks withFaces(List<FaceName> v) => _copy(faces: v);

  PhotoMarks _copy({
    int? stars,
    bool? rejected,
    Set<String>? labels,
    Set<String>? albums,
    Set<String>? keywords,
    PhotoEdit? edit,
    List<FaceName>? faces,
  }) =>
      PhotoMarks(
        stars: stars ?? this.stars,
        color: color,
        rejected: rejected ?? this.rejected,
        labels: labels ?? this.labels,
        albums: albums ?? this.albums,
        keywords: keywords ?? this.keywords,
        editPick: editPick,
        edit: edit ?? this.edit,
        faces: faces ?? this.faces,
      );

  /// Only what is set.
  Map<String, Object?> toJson() => {
        if (stars != 0) 'stars': stars,
        if (color != null) 'color': color!.name,
        if (rejected) 'rejected': true,
        if (labels.isNotEmpty) 'labels': labels.toList(),
        if (albums.isNotEmpty) 'albums': albums.toList(),
        if (keywords.isNotEmpty) 'keywords': keywords.toList(),
        if (editPick != null) 'editPick': editPick!.name,
        if (!edit.isNone) 'edit': edit.toJson(),
        if (faces.isNotEmpty) 'faces': [for (final f in faces) f.toJson()],
      };

  static PhotoMarks fromJson(Map<String, Object?> j) => PhotoMarks(
        stars: ((j['stars'] as num?)?.toInt() ?? 0).clamp(0, 5),
        color: PhotoColor.values.asNameMap()[j['color']],
        rejected: j['rejected'] == true,
        labels: _strings(j['labels']),
        albums: _strings(j['albums']),
        keywords: _strings(j['keywords']),
        editPick: PhotoKind.values.asNameMap()[j['editPick']],
        edit: PhotoEdit.fromJson(j['edit']),
        faces: j['faces'] is List
            ? [for (final f in j['faces'] as List) FaceName.fromJson((f as Map).cast())]
            : const [],
      );

  static Set<String> _strings(Object? list) =>
      list is List && list.isNotEmpty ? {for (final v in list) '$v'} : const {};

  static bool _same(Set<String> a, Set<String> b) =>
      a.length == b.length && a.containsAll(b);

  @override
  bool operator ==(Object other) =>
      other is PhotoMarks &&
      other.stars == stars &&
      other.color == color &&
      other.rejected == rejected &&
      other.editPick == editPick &&
      other.edit == edit &&
      other.faces.length == faces.length &&
      faces.every(other.faces.contains) &&
      _same(other.labels, labels) &&
      _same(other.albums, albums) &&
      _same(other.keywords, keywords);

  @override
  int get hashCode => Object.hash(
      stars, color, rejected, editPick, labels.length, albums.length,
      keywords.length, edit, faces.length);
}

/// One photo the library knows: a RAW file, a JPEG file, or both. Immutable.
class PhotoRecord {
  const PhotoRecord({
    required this.id,
    required this.dir,
    required this.key,
    required this.files,
    this.marks = PhotoMarks.none,
  });

  /// Never changes.
  final String id;

  /// The folder the files are in.
  final String dir;

  /// The name both files share, in lower case (see [photoKeyOf]).
  final String key;
  final Map<PhotoKind, FileMark> files;
  final PhotoMarks marks;

  /// The edits for the file of [photo] that is edited now. None when they
  /// were made on its other file, which is gone.
  PhotoEdit editsOn(Photo photo) =>
      marks.fileOf(photo).kind == _editKind ? marks.edit : PhotoEdit.none;

  /// The file the edits were made on. Before ClipForge noted it: the JPEG,
  /// if there ever was one.
  PhotoKind get _editKind =>
      marks.editPick ??
      (files.containsKey(PhotoKind.jpeg) ? PhotoKind.jpeg : PhotoKind.raw);

  PhotoRecord withMarks(PhotoMarks m) =>
      PhotoRecord(id: id, dir: dir, key: key, files: files, marks: m);

  PhotoRecord at(String dir, String key, Map<PhotoKind, FileMark> files) =>
      PhotoRecord(id: id, dir: dir, key: key, files: files, marks: marks);

  Map<String, Object?> toJson() => {
        'id': id,
        'dir': dir,
        'key': key,
        for (final e in files.entries) e.key.name: e.value.toJson(),
        ...marks.toJson(),
      };

  static PhotoRecord fromJson(Map<String, Object?> j) => PhotoRecord(
        id: j['id'] as String,
        dir: j['dir'] as String,
        key: j['key'] as String,
        files: {
          for (final k in PhotoKind.values)
            if (j[k.name] case final Map<Object?, Object?> f)
              k: FileMark.fromJson(f.cast()),
        },
        marks: PhotoMarks.fromJson(j),
      );
}

/// A label, an album or a person: a name that can change, and an id that does not.
class PhotoTag {
  const PhotoTag(this.id, this.name);
  final String id;
  final String name;

  Map<String, Object?> toJson() => {'id': id, 'name': name};
  static PhotoTag fromJson(Map<String, Object?> j) =>
      PhotoTag(j['id'] as String, j['name'] as String);
}

/// A folder that was opened on the Photos page.
class PhotoFolder {
  const PhotoFolder(this.path, {this.subfolders = false, this.openedMs = 0});
  final String path;

  /// When it was opened last; 0: before ClipForge noted it.
  final int openedMs;

  /// Photos in folders inside this one are shown too.
  final bool subfolders;

  Map<String, Object?> toJson() =>
      {
        'path': path,
        if (subfolders) 'subfolders': true,
        if (openedMs > 0) 'opened': openedMs,
      };
  static PhotoFolder fromJson(Map<String, Object?> j) =>
      PhotoFolder(j['path'] as String,
          subfolders: j['subfolders'] == true,
          openedMs: (j['opened'] as num?)?.toInt() ?? 0);
}

/// One undo step: what the marks (and the lists of labels and albums) were
/// before and after.
class PhotoStep {
  const PhotoStep({
    required this.name,
    this.before = const {},
    this.after = const {},
    this.labelsBefore,
    this.labelsAfter,
    this.albumsBefore,
    this.albumsAfter,
    this.peopleBefore,
    this.peopleAfter,
  });

  /// "4 stars on 3 photos".
  final String name;

  /// Marks by record id.
  final Map<String, PhotoMarks> before, after;

  /// Null: not changed by this step.
  final List<PhotoTag>? labelsBefore, labelsAfter, albumsBefore, albumsAfter,
      peopleBefore, peopleAfter;

  static Map<String, Object?> _marks(Map<String, PhotoMarks> m) =>
      {for (final e in m.entries) e.key: e.value.toJson()};
  static Map<String, PhotoMarks> _readMarks(Object? j) => {
        if (j is Map)
          for (final e in j.entries)
            '${e.key}': PhotoMarks.fromJson((e.value as Map).cast()),
      };

  Map<String, Object?> toJson() => {
        'name': name,
        'before': _marks(before),
        'after': _marks(after),
        if (labelsBefore != null) 'labelsBefore': tagsToJson(labelsBefore!),
        if (labelsAfter != null) 'labelsAfter': tagsToJson(labelsAfter!),
        if (albumsBefore != null) 'albumsBefore': tagsToJson(albumsBefore!),
        if (albumsAfter != null) 'albumsAfter': tagsToJson(albumsAfter!),
        if (peopleBefore != null) 'peopleBefore': tagsToJson(peopleBefore!),
        if (peopleAfter != null) 'peopleAfter': tagsToJson(peopleAfter!),
      };

  static PhotoStep fromJson(Map<String, Object?> j) => PhotoStep(
        name: '${j['name']}',
        before: _readMarks(j['before']),
        after: _readMarks(j['after']),
        labelsBefore: tagsFromJson(j['labelsBefore']),
        labelsAfter: tagsFromJson(j['labelsAfter']),
        albumsBefore: tagsFromJson(j['albumsBefore']),
        albumsAfter: tagsFromJson(j['albumsAfter']),
        peopleBefore: tagsFromJson(j['peopleBefore']),
        peopleAfter: tagsFromJson(j['peopleAfter']),
      );
}

List<Object?> tagsToJson(List<PhotoTag> tags) =>
    [for (final t in tags) t.toJson()];
List<PhotoTag>? tagsFromJson(Object? j) => j is List
    ? [for (final t in j) PhotoTag.fromJson((t as Map).cast())]
    : null;

/// Everything in the photo data file at one moment. The lists are copies,
/// so it can be written while the library changes on.
class PhotoLibraryData {
  const PhotoLibraryData({
    this.records = const [],
    this.labels = const [],
    this.albums = const [],
    this.people = const [],
    this.folders = const [],
    this.undo = const [],
    this.redo = const [],
  });

  /// A library nobody has used yet.
  factory PhotoLibraryData.fresh() => PhotoLibraryData(labels: [
        for (var i = 0; i < kFirstLabels.length; i++)
          PhotoTag('label-${i + 1}', kFirstLabels[i]),
      ]);

  final List<PhotoRecord> records;
  final List<PhotoTag> labels, albums, people;

  /// Newest first.
  final List<PhotoFolder> folders;
  final List<PhotoStep> undo, redo;

  Map<String, Object?> toJson() => {
        'photoSchemaVersion': kPhotoSchemaVersion,
        'labels': tagsToJson(labels),
        'albums': tagsToJson(albums),
        if (people.isNotEmpty) 'people': tagsToJson(people),
        'folders': [for (final f in folders) f.toJson()],
        'photos': [for (final r in records) r.toJson()],
        'undo': [for (final s in undo) s.toJson()],
        'redo': [for (final s in redo) s.toJson()],
      };

  /// Throws a [FormatException] when [j] is not a photo library.
  static PhotoLibraryData fromJson(Map<String, Object?> j) {
    if (j['photoSchemaVersion'] is! num || j['photos'] is! List) {
      throw const FormatException('not a photo library');
    }
    try {
      List<T> all<T>(String key, T Function(Map<String, Object?>) read) => [
            for (final v in (j[key] as List?) ?? const [])
              read((v as Map).cast()),
          ];
      return PhotoLibraryData(
        labels: tagsFromJson(j['labels']) ?? const [],
        albums: tagsFromJson(j['albums']) ?? const [],
        people: tagsFromJson(j['people']) ?? const [],
        folders: all('folders', PhotoFolder.fromJson),
        records: all('photos', PhotoRecord.fromJson),
        undo: all('undo', PhotoStep.fromJson),
        redo: all('redo', PhotoStep.fromJson),
      );
    } on TypeError catch (e) {
      throw FormatException('damaged photo library: $e');
    }
  }
}

/// Windows and macOS see "Photos" and "photos" as the same folder.
final bool _foldersIgnoreCase = Platform.isWindows || Platform.isMacOS;

/// [path] in the form folders are compared in.
String folderKey(String path) {
  final n = p.normalize(path);
  return _foldersIgnoreCase ? n.toLowerCase() : n;
}

/// True when [dir] is [root] or inside it.
bool isInFolder(String dir, String root) {
  final d = folderKey(dir), r = folderKey(root);
  return d == r || p.isWithin(r, d);
}
