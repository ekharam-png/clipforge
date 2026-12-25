import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../../core/photos/face_match.dart';
import '../../core/photos/photo_library.dart';
import '../../core/photos/photo_scan.dart';
import '../../media/photos/face_index.dart';
import '../../media/photos/photo_engine.dart';
import '../../media/photos/photo_reader.dart';
import 'photo_session.dart';

/// One face in a photo of the open folder.
class SeenFace {
  SeenFace(this.photo, this.face, this.person, this.not);
  final Photo photo;
  final FoundFace face;

  /// Who it is, as the user said; null: no name yet.
  final String? person;

  /// Who it is not.
  final Set<String> not;
}

/// Looks for faces and offers who they may be. Everything on this computer,
/// and only after the user asked for it.
class PhotoPeople extends ChangeNotifier {
  PhotoPeople(this.session, this.index);
  final PhotoSession session;
  final FaceIndex index;

  /// Loaded when the People window opens for the first time.
  Future<void> get ready => _ready ??= _load();
  Future<void>? _ready;
  bool loaded = false;

  /// The file that tells faces apart is there.
  bool hasModel = false;

  Future<void> _load() async {
    try {
      hasModel = await index.model.exists();
      await index.load();
    } catch (_) {
      // Then every photo is looked at again.
    }
    if (_disposed) return;
    loaded = true;
    await sort();
  }

  /// False: not the right file.
  Future<bool> useModel(String path) async {
    final ok = await index.useModel(path);
    if (_disposed) return ok;
    hasModel = hasModel || ok;
    notifyListeners();
    return ok;
  }

  // Looking -------------------------------------------------------------------

  bool searching = false;
  bool _stop = false, _disposed = false;
  Completer<void>? _paused;
  final Set<String> _failed = {};

  /// Photos of the open folder that were not looked at yet.
  List<Photo> get left => [
        for (final f in session.photos)
          if (index[f.main.print] == null && !_failed.contains(f.main.stamp)) f,
      ];

  /// Photos that could not be looked at.
  int get failed =>
      session.photos.where((f) => _failed.contains(f.main.stamp)).length;

  void pause() => _paused ??= Completer();
  void resume() {
    _paused?.complete();
    _paused = null;
  }

  void stop() => _stop = true;

  Future<void> search() async {
    if (searching || !hasModel || !PhotoEngine.available) return;
    searching = true;
    _stop = false;
    notifyListeners();
    // One of its own: the photo on the screen does not wait for it.
    final engine = PhotoEngine();
    final folder = session.folder;
    try {
      for (final photo in left) {
        await _paused?.future;
        if (_stop || _disposed || !identical(folder, session.folder)) break;
        final file = photo.main;
        try {
          final info = await session.reader.info(file, when: ReadWhen.later);
          if (index[info.print] != null) continue;
          final jpeg = await session.reader
              .picture(file, minSide: 1920, when: ReadWhen.later);
          if (info.print == null || jpeg == null || jpeg.isEmpty) {
            _failed.add(file.stamp);
          } else {
            await index.add(info.print!,
                await engine.faces(jpeg, model: index.model.path));
          }
        } on PhotoReadCancelled {
          break;
        } catch (_) {
          _failed.add(file.stamp);
        }
        await sort();
      }
    } finally {
      searching = false;
      await engine.close();
      if (!_disposed) await sort();
    }
  }

  // Sorting -------------------------------------------------------------------

  /// The faces with this name, those to ask about, and the rest, alike ones
  /// together.
  Map<String, List<SeenFace>> named = const {}, offers = const {};
  List<List<SeenFace>> groups = const [];
  bool _sorting = false, _again = false;

  /// Puts the faces of the open folder in order again.
  Future<void> sort() async {
    if (_disposed || !loaded) return;
    if (_sorting) {
      _again = true;
      return;
    }
    _sorting = true;
    do {
      _again = false;
      final marker = session.marker;
      final known = <String, List<FoundFace>>{};
      for (final r in marker.records) {
        final faces = r.marks.faces.isEmpty ? null : index.of(r);
        if (faces == null) continue;
        for (final n in r.marks.faces) {
          if (n.no) continue;
          final list = known[n.person] ??= [];
          if (list.length >= 20) continue;
          list.addAll(faces.where((f) => n.isAt(f.at)).take(1));
        }
      }
      final withName = <String, List<SeenFace>>{};
      final rest = <SeenFace>[];
      for (final photo in session.photos) {
        final found = index[photo.main.print];
        if (found == null) continue;
        final names = session.marksOf(photo).faces;
        for (final f in found) {
          final here = [for (final n in names) if (n.isAt(f.at)) n];
          final who = here.where((n) => !n.no).firstOrNull?.person;
          final seen = SeenFace(photo, f, who,
              {for (final n in here) if (n.no) n.person});
          who == null ? rest.add(seen) : (withName[who] ??= []).add(seen);
        }
      }
      final sorted = await _sorted(
          [for (final f in rest) f.face], known, [for (final f in rest) f.not]);
      if (_disposed) return;
      named = withName;
      final asked = <String, List<SeenFace>>{};
      sorted.offers.forEach((i, who) => (asked[who] ??= []).add(rest[i]));
      offers = asked;
      groups = [
        for (final g in sorted.groups) [for (final i in g) rest[i]],
      ];
      notifyListeners();
    } while (_again);
    _sorting = false;
  }

  static Future<SortedFaces> _sorted(List<FoundFace> faces,
          Map<String, List<FoundFace>> known, List<Set<String>> not) =>
      faces.length < 60
          ? Future.value(sortFaces(faces, known, not))
          : Isolate.run(() => sortFaces(faces, known, not));

  // Names ---------------------------------------------------------------------

  /// Says who [faces] are, or with [no] who not; one undo step.
  Future<PhotoTag?> name(List<SeenFace> faces, String name, {bool no = false}) =>
      session.nameFaces(faces, name, no: no);

  /// Forgets every face and every name, for good.
  Future<void> forgetAll() async {
    stop();
    while (searching) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await session.forgetPeople();
    await index.forget();
    _failed.clear();
    await sort();
  }

  @override
  void dispose() {
    _disposed = true;
    resume();
    super.dispose();
  }
}
