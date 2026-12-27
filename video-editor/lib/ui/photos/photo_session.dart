import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/background_work.dart';
import '../../core/perf_log.dart';
import '../../core/photos/photo_edit.dart';
import '../../core/photos/photo_filter.dart';
import '../../core/photos/photo_library.dart';
import '../../core/photos/photo_marker.dart';
import '../../core/photos/photo_match.dart';
import '../../core/photos/photo_rejects.dart';
import '../../core/photos/photo_scan.dart';
import '../../core/photos/photo_store.dart';
import '../../core/storage/project_lock.dart';
import '../../media/photos/face_index.dart';
import '../../media/photos/photo_cache.dart';
import '../../media/photos/photo_engine.dart';
import '../../media/photos/photo_info.dart';
import '../../media/photos/photo_look.dart';
import '../../media/photos/photo_reader.dart';
import '../../media/photos/recycle_bin.dart';
import 'copied_look.dart';
import 'photo_people.dart';
import 'photo_pictures.dart';

/// The Photos page is for Windows and Macs. (Tests on Linux say yes.)
final photosSupportedProvider =
    Provider<bool>((ref) => Platform.isWindows || Platform.isMacOS);

/// Where the marks are: next to the video projects, never next to photos.
final photoDataDirProvider = Provider<Future<String> Function()>((ref) =>
    () async => p.join((await getApplicationDocumentsDirectory()).path,
        'ClipForge', 'photos'));

/// Where the small pictures are.
final photoCacheDirProvider = Provider<Future<String> Function()>((ref) =>
    () async =>
        p.join((await getApplicationSupportDirectory()).path, 'photo-cache'));

/// Where it is noted what faces look like: on this computer only.
final photoFacesDirProvider = Provider<Future<String> Function()>((ref) =>
    () async =>
        p.join((await getApplicationSupportDirectory()).path, 'photo-faces'));

final recycleBinProvider = Provider<RecycleBin>((ref) => systemRecycleBin());

enum PhotoView { grid, one, compare, edit }

/// Everything the open Photos page knows and does.
class PhotoSession extends ChangeNotifier {
  PhotoSession._(this.store, this.marker, this.cache, this.bin, String facesDir,
      this._lock, {this.note}) {
    people = PhotoPeople(this, FaceIndex(facesDir));
    saver = PhotoSaver(marker, store, onState: notifyListeners);
    marker.addListener(_onMarks);
    BackgroundWork.instance.add(_background);
    unawaited(cache.tidy().catchError((Object _) => 0));
  }

  /// Opens the photo data. Throws when it cannot be used (a newer
  /// ClipForge wrote it, another window has it open).
  static Future<PhotoSession> open({
    required String dataDir,
    required String cacheDir,
    required String facesDir,
    required RecycleBin bin,
  }) async {
    await Directory(dataDir).create(recursive: true);
    final check = await checkProjectLock(dataDir);
    if (check.isHeld && check.info?.pid != currentPid) {
      throw const PhotosOpenElsewhere();
    }
    final store = PhotoStore(dataDir);
    final loaded = await store.load();
    return PhotoSession._(
      store,
      PhotoMarker(loaded.data),
      PhotoCache(cacheDir),
      bin,
      facesDir,
      AppProjectLock(dataDir)..acquire(),
      note: loaded.damagedFile == null && !loaded.recovered
          ? null
          : loaded.recovered
              ? 'The newest file with your marks was damaged. ClipForge uses '
                  'the one before it, so the last changes may be missing.'
              : 'The file with your marks was damaged and could not be '
                  'used. It was kept as ${p.basename(loaded.damagedFile!)}.',
    );
  }

  final PhotoStore store;
  final PhotoMarker marker;
  final PhotoCache cache;
  final RecycleBin bin;
  final AppProjectLock _lock;
  late final PhotoSaver saver;
  final PhotoReader reader = PhotoReader();
  late final PhotoPeople people;

  /// Draws the photo on the screen; the small pictures have one of their
  /// own, so that a slider never waits for them.
  final PhotoEngine engine = PhotoEngine();
  final PhotoEngine _smallEngine = PhotoEngine();
  late final PhotoThumbs thumbs =
      PhotoThumbs(reader, cache, engine: _smallEngine);

  late final BackgroundTask _background = BackgroundTask(
    'small pictures of photos',
    busy: () => thumbs.busy || reader.busy || people.searching,
    pause: () {
      reader.pause();
      thumbs.pause();
      people.pause();
    },
    resume: () {
      reader.resume();
      thumbs.resume();
      people.resume();
    },
  );

  /// Something the user should know once (closed with [closeNote]).
  String? note;
  void closeNote() {
    note = null;
    notifyListeners();
  }

  bool _disposed = false;

  // The folder ----------------------------------------------------------------

  PhotoFolder? folder;
  List<Photo> photos = const [];
  bool scanning = false;

  /// Why the folder could not be opened.
  String? folderProblem;
  int unreadableFolders = 0;

  /// Photo id -> record id.
  Map<String, String> _of = {};
  Set<String> _unsure = {};
  int _round = 0;

  /// Marks are still being looked for (moved or renamed photos).
  bool get checkingMarks => _reading && _unsure.isNotEmpty;
  bool _reading = false;

  /// Remembered folders that are not where they were.
  Set<String> lostFolders = {};

  /// A lost folder whose photos seem to be in the open one.
  PhotoFolder? foundAgain;

  /// Completes when every file was read and every small picture is made.
  Future<void> get allDone => _allDone;
  Future<void> _allDone = Future.value();

  Future<void> checkFolders() async {
    final lost = <String>{};
    for (final f in marker.folders) {
      if (!await Directory(f.path).exists()) lost.add(f.path);
    }
    if (_disposed || setEquals(lost, lostFolders)) return;
    lostFolders = lost;
    notifyListeners();
  }

  /// Opens [path] and shows its photos.
  /// [remember]: it goes on the list of folders.
  Future<void> openFolder(String path,
      {bool? subfolders, bool remember = true}) async {
    final key = folderKey(path);
    final known =
        marker.folders.where((f) => folderKey(f.path) == key).firstOrNull;
    final next = PhotoFolder(p.normalize(path),
        subfolders: subfolders ?? known?.subfolders ?? false);
    final same = folder != null && folderKey(folder!.path) == key;
    folder = next;
    if (!same) {
      photos = const [];
      _select(null);
      filter = const PhotoFilter();
    }
    view = PhotoView.grid;
    await _scan();
    if (remember && folderProblem == null && !_disposed && identical(folder, next)) {
      marker.openedFolder(next);
    }
    unawaited(checkFolders());
    _lookLater();
  }

  /// Reads the open folder again.
  Future<void> reload() => _scan();

  // Files that come, go or change while the folder is open. Photos are
  // never held on to: every few seconds, and before anything is done to a
  // photo, ClipForge looks whether it is still the same file.

  /// Tells the user something in passing.
  void Function(String text)? onSay;

  static const _lookEvery = Duration(seconds: 3);
  Timer? _nextLook;
  Future<void>? _looking;
  bool _moving = false;

  void _lookLater([Duration after = _lookEvery]) {
    _nextLook?.cancel();
    if (_disposed) return;
    _nextLook = Timer(after, () async {
      final time = Stopwatch()..start();
      await lookAgain();
      // A slow drive is asked less often.
      _lookLater(_lookEvery + time.elapsed * 10);
    });
  }

  /// Brings the page up to date when files of the folder changed. Marks of
  /// a replaced photo stay with the photo they were given to.
  Future<void> lookAgain({bool quiet = false}) =>
      _looking ??= _lookAgain(quiet).whenComplete(() => _looking = null);

  Future<void> _lookAgain(bool quiet) async {
    final f = folder;
    if (f == null || scanning || _moving || _disposed) return;
    final round = _round;
    bool late() => _disposed || round != _round || scanning || _moving;
    final PhotoScan scan;
    try {
      scan = await reader.scan(f.path, subfolders: f.subfolders);
    } on FileSystemException {
      // Its drive was taken out, say.
      if (!late() && folderProblem == null) await _scan();
      return;
    }
    if (late()) return;
    final now = {
      for (final photo in scan.photos)
        for (final x in photo.files) x.stamp,
    };
    if (folderProblem == null &&
        setEquals(now, {
          for (final photo in photos)
            for (final x in photo.files) x.stamp,
        })) {
      return;
    }
    _update(scan, quiet: quiet);
  }

  /// [lookAgain], but never with a look that began before now.
  Future<void> _refresh() async {
    await _looking;
    await lookAgain(quiet: true);
  }

  void _update(PhotoScan scan, {required bool quiet}) {
    final round = ++_round;
    final before = {for (final photo in photos) photo.id: photo};
    final files = {
      for (final photo in photos)
        for (final f in photo.files) f.stamp: f,
    };
    final shown = _onScreen;
    // What did not change stays as it is, with all that is known about it.
    photos = [
      for (final photo in scan.photos)
        switch (before[photo.id]) {
          final old? when _sameFiles(old, photo) => old,
          _ => Photo(
              dir: photo.dir,
              key: photo.key,
              raw: files[photo.raw?.stamp] ?? photo.raw,
              jpeg: files[photo.jpeg?.stamp] ?? photo.jpeg),
        },
    ];
    unreadableFolders = scan.unreadableFolders;
    folderProblem = null;
    final after = {for (final photo in photos) photo.id: photo};
    final other = [
      for (final f in shown)
        if (after[f.id] case final now? when !identical(now, f)) f,
    ];
    final gone = [
      for (final f in before.values)
        if (!after.containsKey(f.id)) f,
    ];
    if (other.isNotEmpty || shown.any(gone.contains)) draft.value = null;
    // The next one takes its place, but not under the sliders.
    if (view == PhotoView.edit && shown.any(gone.contains)) {
      view = PhotoView.one;
    }
    _match();
    _keepSelection();
    notifyListeners();
    _allDone = _readAll(round);
    if (quiet) return;
    if (gone.isNotEmpty) {
      onSay?.call(gone.length == 1
          ? '${gone.single.title} is not in the folder any more.'
          : '${gone.length} photos are not in the folder any more.');
    } else if (other.isNotEmpty) {
      onSay?.call('${other.first.title} was changed outside ClipForge. '
          'You see it as it is now.');
    }
  }

  static bool _sameFiles(Photo a, Photo b) =>
      a.raw?.stamp == b.raw?.stamp && a.jpeg?.stamp == b.jpeg?.stamp;

  /// The large pictures.
  List<Photo> get _onScreen => switch (view) {
        PhotoView.grid => const [],
        PhotoView.one || PhotoView.edit => [?current],
        PhotoView.compare => [?left, ?right],
      };

  static Future<bool> _isGone(Photo photo) async =>
      (await Future.wait([for (final f in photo.files) f.findGone()]))
          .any((why) => why != null);

  /// The photos on the screen, right after they were opened.
  Future<void> _lookAtShown() async {
    for (final photo in _onScreen) {
      if (!await _isGone(photo)) continue;
      if (_disposed) return;
      await _looking;
      return lookAgain();
    }
  }

  /// Those of [on] that are still the files the user saw. For the others
  /// the page is brought up to date and the user is told.
  Future<List<Photo>> unchanged(List<Photo> on) async {
    final gone = await Future.wait([for (final f in on) _isGone(f)]);
    final other = [for (final (i, f) in on.indexed) if (gone[i]) f];
    if (other.isEmpty || _disposed) return on;
    await _refresh();
    if (_disposed) return const [];
    final there = other.length == 1 &&
        photos.any((f) => f.id == other.single.id);
    onSay?.call(other.length > 1
        ? '${other.length} photos were changed or taken away outside '
            'ClipForge. Nothing was done to them.'
        : there
            ? '${other.single.title} was changed outside ClipForge. You see '
                'it as it is now; nothing was done to it.'
            : '${other.single.title} is not in the folder any more.');
    return [for (final (i, f) in on.indexed) if (!gone[i]) f];
  }

  // Files that cannot be shown.

  final Map<String, String> _bad = {};

  /// False: nothing in [photo] can be shown, so there is nothing to edit.
  bool canShow(Photo photo) => photo.files.any((f) => !_bad.containsKey(f.stamp));

  /// The file that would be saved can be.
  bool canSave(Photo photo) => !_bad.containsKey(fileOf(photo).stamp);

  /// A picture of [file] did not come: finds out why.
  Future<void> failed(PhotoFile file) async {
    if (_bad.containsKey(file.stamp)) return;
    if (await file.findGone() != null) {
      await _looking;
      return lookAgain();
    }
    try {
      final bytes = await reader.picture(file, minSide: 256);
      if (bytes != null && bytes.isNotEmpty) {
        (await decodePhoto(bytes, 64)).dispose();
        return;
      }
    } on PhotoReadCancelled {
      return;
    } catch (_) {}
    if (_disposed) return;
    _bad[file.stamp] = 'This picture cannot be shown.';
    notifyListeners();
  }

  Future<void> _scan() async {
    final f = folder;
    if (f == null) return;
    final round = ++_round;
    scanning = true;
    folderProblem = null;
    foundAgain = null;
    _bad.clear();
    reader.clear();
    thumbs.clear();
    notifyListeners();
    final done = PerfLog.instance.span('photos: list a folder');
    try {
      final scan = await reader.scan(f.path, subfolders: f.subfolders);
      if (_disposed || round != _round) return;
      photos = scan.photos;
      unreadableFolders = scan.unreadableFolders;
      done('${photos.length} photos');
    } on FileSystemException {
      if (_disposed || round != _round) return;
      done('failed');
      photos = const [];
      folderProblem = 'This folder cannot be opened. It may have been moved '
          'or renamed, or its drive is not connected.';
    } finally {
      if (round == _round) scanning = false;
    }
    _match();
    _keepSelection();
    notifyListeners();
    _allDone = _readAll(round);
  }

  void _match() {
    final found = matchPhotos(photos, marker.records);
    _of = found.of;
    _unsure = found.unsure;
    _place();
    _refilter();
  }

  void _place([Iterable<Photo>? some]) => marker.place({
        for (final photo in some ?? photos) ?_of[photo.id]: photo,
      });

  /// Reads every file once (for the marks of moved and renamed photos) and
  /// makes the small pictures, both while nothing else is needed.
  Future<void> _readAll(int round) async {
    final all = photos;
    _reading = true;
    final small =
        thumbs.makeAll([for (final f in all) (fileOf(f), editOf(f, fileOf(f)))]);
    try {
      final files = [for (final photo in all) ...photo.files];
      final infos = await Future.wait(
          [for (final f in files) reader.info(f, when: ReadWhen.later)]);
      for (final (i, info) in infos.indexed) {
        if (info.problem == PhotoProblem.empty ||
            info.problem == PhotoProblem.notAPhoto) {
          _bad[files[i].stamp] = problemText(files[i], info)!;
        }
      }
    } catch (_) {
      // Another folder was opened, or the page closed.
    }
    if (_disposed || round != _round) return;
    _reading = false;
    _match();
    unawaited(people.sort());
    await checkFolders();
    if (_disposed || round != _round) return;
    _lookForLostFolder();
    notifyListeners();
    await small;
  }

  void _lookForLostFolder() {
    foundAgain = null;
    final here = [for (final f in photos) if (!_of.containsKey(f.id)) f];
    if (here.isEmpty) return;
    for (final f in marker.folders) {
      if (!lostFolders.contains(f.path)) continue;
      final found = matchPhotos(here, _under(f.path), moved: true).of.length;
      if (found > 0) {
        foundAgain = f;
        return;
      }
    }
  }

  List<PhotoRecord> _under(String path) => [
        for (final r in marker.records)
          if (isInFolder(r.dir, path) && !r.marks.isEmpty) r,
      ];

  /// "The folder [old] is at [now]": opens it and matches the photos by
  /// content. Returns how many photos got their marks back, of how many.
  Future<(int, int)> relocate(PhotoFolder old, String now) async {
    final had = _under(old.path);
    final open = folder;
    if (open == null || folderKey(open.path) != folderKey(now) || scanning) {
      await openFolder(now, subfolders: old.subfolders);
    }
    if (folderProblem != null) return (0, had.length);
    final round = _round;
    await Future.wait([
      for (final photo in photos)
        for (final f in photo.files) reader.info(f, when: ReadWhen.soon),
    ]).catchError((Object _) => <Never>[]);
    if (_disposed || round != _round) return (0, had.length);
    _match();
    final free = [
      for (final f in photos)
        if (marksOf(f).isEmpty) f,
    ];
    final found = matchPhotos(free, had, moved: true);
    // These photos belong to the old records from now on.
    _of.addAll(found.of);
    _place(free);
    if (found.of.isNotEmpty) marker.forgetFolder(old.path);
    foundAgain = null;
    _match();
    notifyListeners();
    unawaited(checkFolders());
    return (found.of.length, had.length);
  }

  // Marks ---------------------------------------------------------------------

  PhotoMarks marksOf(Photo photo) => _recordOf(photo)?.marks ?? PhotoMarks.none;

  PhotoRecord? _recordOf(Photo photo) {
    final id = _of[photo.id];
    return id == null ? null : marker.record(id);
  }

  Future<void> _marking = Future.value();

  /// Changes the marks of [on] as one undo step. [what] is its name; the
  /// number of photos is added.
  Future<void> mark(
          List<Photo> on, String what, PhotoMarks Function(PhotoMarks) change) =>
      markEach(on, what, (_, m) => change(m));

  /// The same with a change of its own for every photo.
  Future<void> markEach(List<Photo> on, String what,
      PhotoMarks Function(Photo, PhotoMarks) change) {
    if (on.isEmpty) return Future.value();
    return _marking = _marking.then((_) => _mark(on, what, change));
  }

  Future<void> _mark(List<Photo> on, String what,
      PhotoMarks Function(Photo, PhotoMarks) change) async {
    on = await unchanged(on);
    if (_disposed || on.isEmpty) return;
    // Are there marks for them from before? Then those are changed.
    final unsure = [for (final f in on) if (_unsure.contains(f.id)) f];
    if (unsure.isNotEmpty) {
      await _read(unsure);
      if (_disposed) return;
      _match();
    }
    // The folder may have been read again meanwhile.
    final changes = <String, PhotoMarks Function(PhotoMarks)>{};
    for (final photo in on) {
      final id = marker.ensureRecord(photo, known: _of[photo.id]);
      _of[photo.id] = id;
      changes[id] = (m) => change(photo, m);
    }
    marker.changeEach(
        changes, on.length == 1 ? what : '$what (${on.length} photos)');
    unawaited(_read(on).then((_) {
      if (!_disposed) _place(on);
    }));
  }

  /// Says who faces are, or with [no] who not, as one undo step.
  Future<PhotoTag?> nameFaces(List<SeenFace> faces, String name,
      {bool no = false}) {
    PhotoTag? person;
    final done = _marking.then((_) async {
      final there = {...await unchanged({for (final f in faces) f.photo}.toList())};
      faces = [for (final f in faces) if (there.contains(f.photo)) f];
      if (_disposed || faces.isEmpty) return;
      final places = <String, List<List<double>>>{};
      for (final f in faces) {
        final id = marker.ensureRecord(f.photo, known: _of[f.photo.id]);
        _of[f.photo.id] = id;
        (places[id] ??= []).add(f.face.at);
      }
      person = marker.nameFaces(places, name, no: no);
      _place([for (final f in faces) f.photo]);
    });
    _marking = done;
    return done.then((_) => person);
  }

  /// Forgets everybody, also in the undo steps and in the file of the time
  /// before.
  Future<void> forgetPeople() async {
    await _marking;
    marker.forgetPeople();
    setFilter(filter.copyWith(people: const {}));
    await saver.flush();
    if (saver.lastError == null) await store.dropPrevious();
  }

  Future<void> _read(List<Photo> some) async {
    try {
      await Future.wait([
        for (final photo in some)
          for (final f in photo.files) reader.info(f, when: ReadWhen.soon),
      ]);
    } catch (_) {}
  }

  // Edits ---------------------------------------------------------------------

  /// The file of [photo] that is edited: of a pair the one that was picked.
  PhotoFile fileOf(Photo photo) => marksOf(photo).fileOf(photo);

  /// How [file] of [photo] is shown. The edits belong to one file of a pair.
  PhotoEdit editOf(Photo photo, PhotoFile file) =>
      PhotoEngine.available && identical(file, fileOf(photo))
          ? editsOf(photo)
          : PhotoEdit.none;

  /// The edits of the file of [photo] that is edited.
  PhotoEdit editsOf(Photo photo) =>
      _recordOf(photo)?.editsOn(photo) ?? PhotoEdit.none;

  /// [photo] was edited, but on its other file, which is gone. Those edits
  /// are kept, and are not put on this file by themselves.
  bool hasEditsLeft(Photo photo) =>
      !marksOf(photo).edit.isNone && editsOf(photo).isNone;

  /// Puts them on the file that is there.
  Future<void> takeEditsLeft(Photo photo) {
    final kind = fileOf(photo).kind;
    return mark(
        [photo],
        'Use the edits on the ${kind == PhotoKind.raw ? 'RAW' : 'JPEG'}',
        (m) => m.withEditPick(kind));
  }

  /// Why [file] cannot be edited; null: it can, or that is not known yet
  /// ([check] finds out).
  String? cannotEdit(PhotoFile file) => PhotoEngine.available
      ? _bad[file.stamp] ?? _cannot[file.stamp]
      : 'This build of ClipForge was made without photo editing.';
  final Map<String, String?> _cannot = {};

  Future<void> check(PhotoFile file) async {
    if (file.kind != PhotoKind.raw ||
        !PhotoEngine.available ||
        _cannot.containsKey(file.stamp)) {
      return;
    }
    _cannot[file.stamp] = null;
    try {
      _rawFrames[file.stamp] = await engine.rawFrame(file);
    } on PhotoEngineError catch (e) {
      if (_disposed) return;
      _cannot[file.stamp] = e.message;
      notifyListeners();
    }
  }

  final Map<String, PhotoFrame> _rawFrames = {};

  /// While a slider or the crop is dragged: how the photo on the screen
  /// looks now. It becomes an undo step when the mouse button is let go.
  final ValueNotifier<PhotoEdit?> draft = ValueNotifier(null);

  /// Changes the edits of [on] as one undo step.
  Future<void> edit(
          List<Photo> on, String what, PhotoEdit Function(PhotoEdit) change) =>
      markEach(on, what, (photo, m) => _edited(photo, m, change(editsOf(photo))));

  static PhotoMarks _edited(Photo photo, PhotoMarks m, PhotoEdit edit) =>
      m.withEditOf(m.fileOf(photo).kind, edit.withLook(PhotoEngine.look));

  /// Finishes a drag on [photo].
  Future<void> commitDraft(Photo photo, String what) async {
    final d = draft.value;
    if (d == null) return;
    await edit([photo], what, (_) => d);
    if (identical(draft.value, d)) draft.value = null;
  }

  /// The edits that were copied last, and the size of their photo.
  PhotoEdit? copied;
  PhotoFrame? _copiedFrom;

  /// Copies the edits of the current photo; false when it has none.
  Future<bool> copyEdits() async {
    final photo = current;
    if (photo == null || editsOf(photo).isNone) return false;
    copied = editsOf(photo);
    _copiedFrom = null;
    notifyListeners();
    unawaited(_copyLook(photo, copied!));
    _copiedFrom = await frameOf(fileOf(photo));
    return true;
  }

  /// For the clips of a video. With an engine of its own: it goes on when
  /// the page is closed.
  Future<void> _copyLook(Photo photo, PhotoEdit edit) async {
    copiedLook.value = null;
    if (!edit.hasLight || !PhotoEngine.available) return;
    final engine = PhotoEngine();
    try {
      final look = await lookOfPhoto(engine, fileOf(photo), edit);
      if (identical(copied, edit) && !look.isNone) {
        copiedLook.value = CopiedLook(photo.title, look);
      }
    } on PhotoEngineError {
      // No look to offer.
    } finally {
      await engine.close();
    }
  }

  /// Gives the copied light and color to the photos of [targets]; with
  /// [crop] also the crop. Returns how many photos could take them.
  Future<int> pasteEdits({bool crop = false}) async {
    final from = copied;
    final on = targets;
    if (from == null || on.isEmpty || !PhotoEngine.available) return 0;
    final was = _copiedFrom;
    final sizes = <String, PhotoFrame>{};
    if (crop && from.hasFrame) {
      for (final f in on) {
        if (await frameOf(fileOf(f)) case final size?) sizes[f.id] = size;
      }
    }
    await markEach(on, 'Paste edits', (photo, m) {
      var e = editsOf(photo).withLightOf(from);
      final to = sizes[photo.id];
      if (crop && !from.hasFrame) e = e.withoutFrame;
      if (to != null && was != null) e = e.withFrameOf(from, was: was, to: to);
      return _edited(photo, m, e);
    });
    return on.length;
  }

  Future<void> removeEdits() =>
      edit(targets, 'Remove the edits', (_) => PhotoEdit.none);

  /// The size of [file] the right way up; null when it cannot be read.
  Future<PhotoFrame?> frameOf(PhotoFile file) async {
    try {
      if (file.kind == PhotoKind.raw && PhotoEngine.available) {
        return _rawFrames[file.stamp] ??= await engine.rawFrame(file);
      }
      return frameOfInfo(await reader.info(file));
    } catch (_) {
      return null;
    }
  }

  static PhotoFrame? frameOfInfo(PhotoInfo i) {
    final w = (i.best?.width ?? i.width).toDouble();
    final h = (i.best?.height ?? i.height).toDouble();
    if (w == 0 || h == 0) return null;
    return i.orientation >= 5 ? PhotoFrame(h, w) : PhotoFrame(w, h);
  }

  /// The large view with the sliders.
  void showEdit([Photo? photo]) {
    if (photo != null) _select(photo);
    if (view == PhotoView.compare && active != null) _select(active);
    if (current == null) return;
    if (!canShow(current!)) {
      return onSay?.call('${current!.title} cannot be shown, so it cannot be '
          'edited.');
    }
    selected = {_current!};
    view = PhotoView.edit;
    notifyListeners();
    unawaited(_lookAtShown());
  }

  /// How many files went to the Recycle Bin, and the step before that.
  (int, PhotoStep?)? _moved;

  void undo() {
    final (n, before) = _moved ?? (0, null);
    _moved = null;
    if (n > 0 && identical(before, marker.lastStep)) {
      // The mark alone would go away, and the photo would not come back.
      onSay?.call('Undo cannot bring files back from the ${bin.name}. Open '
          'the ${bin.name} and restore ${n == 1 ? 'it' : 'them'}: the marks '
          'are still there.');
      return;
    }
    final what = marker.undoName;
    _tellHidden(marker.undo(), 'Taken back: $what.');
  }

  void redo() {
    final what = marker.redoName;
    _tellHidden(marker.redo(), 'Done again: $what.');
  }

  /// An undo step nobody can see here is told.
  void _tellHidden(Set<String> records, String what) {
    if (records.isEmpty || records.any(_of.values.toSet().contains)) return;
    onSay?.call('$what ${records.length == 1 ? 'That photo is' : 'Those photos are'} '
        'not in this folder now.');
  }

  void _onMarks() {
    if (_disposed) return;
    _refilter();
    unawaited(people.sort());
    notifyListeners();
  }

  // Filter --------------------------------------------------------------------

  PhotoFilter filter = const PhotoFilter();

  /// The photos that fit the filter.
  List<Photo> visible = const [];
  Map<String, int> _index = const {};

  void setFilter(PhotoFilter f) {
    filter = f;
    _refilter();
    notifyListeners();
  }

  void _refilter() {
    final before = visible;
    visible = filter.isEmpty
        ? photos
        : [
            for (final f in photos)
              if (filter.matches(f, marksOf(f))) f,
          ];
    if (identical(before, visible)) return;
    final at = _index[_current] ?? 0;
    _index = {for (final (i, f) in visible.indexed) f.id: i};
    selected = {for (final id in selected) if (_index.containsKey(id)) id};
    if (_current != null && !_index.containsKey(_current)) {
      // The photo left the filter (it got fewer stars): the one that took
      // its place is next.
      final next = visible.isEmpty
          ? null
          : visible[at.clamp(0, visible.length - 1)];
      _current = next?.id;
      if (selected.isEmpty && next != null) selected = {next.id};
      if (next == null && view != PhotoView.grid) view = PhotoView.grid;
    }
    if (view == PhotoView.compare &&
        (left == null || right == null || left!.id == right!.id)) {
      view = PhotoView.one;
    }
  }

  // Selection and views ---------------------------------------------------------

  String? _current;
  String? _anchor;
  Set<String> selected = {};
  PhotoView view = PhotoView.grid;

  /// RAW and JPEG side by side in the large view.
  bool showPair = false;

  Photo? get current => _current == null ? null : _byId(_current!);
  int get currentIndex => _index[_current] ?? -1;
  Photo? _byId(String id) {
    final i = _index[id];
    return i == null ? null : visible[i];
  }

  List<Photo> get selectedPhotos =>
      [for (final f in visible) if (selected.contains(f.id)) f];

  void _select(Photo? photo) {
    _current = _anchor = photo?.id;
    selected = {?photo?.id};
  }

  void _keepSelection() {
    if (_current == null && visible.isNotEmpty) _select(visible.first);
  }

  /// A click in the grid.
  void click(Photo photo, {bool toggle = false, bool range = false}) {
    if (range && _index.containsKey(_anchor)) {
      final a = _index[_anchor]!, b = _index[photo.id]!;
      final (from, to) = a < b ? (a, b) : (b, a);
      selected = {for (var i = from; i <= to; i++) visible[i].id};
      _current = photo.id;
    } else if (toggle) {
      selected = {...selected};
      if (!selected.remove(photo.id)) selected.add(photo.id);
      _current = _anchor = photo.id;
    } else {
      _select(photo);
    }
    notifyListeners();
  }

  void selectAll() {
    selected = {for (final f in visible) f.id};
    notifyListeners();
  }

  /// Goes [by] photos on (or back). [range]: the selection grows with it.
  void step(int by, {bool range = false}) {
    if (visible.isEmpty) return;
    if (view == PhotoView.compare) return _stepCompare(by);
    final at = currentIndex;
    final to = (at < 0 ? 0 : at + by).clamp(0, visible.length - 1);
    if (to == at) return;
    range ? click(visible[to], range: true) : _select(visible[to]);
    notifyListeners();
    unawaited(_lookAtShown());
  }

  void showOne([Photo? photo]) {
    if (photo != null) _select(photo);
    if (current == null) return;
    selected = {_current!};
    view = PhotoView.one;
    notifyListeners();
    unawaited(_lookAtShown());
  }

  void showGrid() {
    if (view == PhotoView.compare && active != null) _select(active);
    view = PhotoView.grid;
    notifyListeners();
  }

  void togglePair() {
    showPair = !showPair;
    notifyListeners();
  }

  // Compare -------------------------------------------------------------------

  String? _left, _right;
  bool rightActive = false;
  Photo? get left => _left == null ? null : _byId(_left!);
  Photo? get right => _right == null ? null : _byId(_right!);

  /// The side that marks and arrow keys go to.
  Photo? get active => rightActive ? right : left;

  /// Compares the two selected photos, or the current one and the next.
  void compare() {
    final two = selectedPhotos;
    if (two.length == 2) {
      _left = two[0].id;
      _right = two[1].id;
    } else {
      final i = currentIndex;
      if (i < 0 || visible.length < 2) return;
      _left = visible[i].id;
      _right = visible[i + 1 < visible.length ? i + 1 : i - 1].id;
    }
    rightActive = false;
    _syncCompare();
    view = PhotoView.compare;
    notifyListeners();
    unawaited(_lookAtShown());
  }

  void activate({required bool right}) {
    if (rightActive == right) return;
    rightActive = right;
    _syncCompare();
    notifyListeners();
  }

  void _syncCompare() {
    _current = rightActive ? _right : _left;
    selected = {?_left, ?_right};
  }

  void _stepCompare(int by) {
    final other = rightActive ? _left : _right;
    var i = currentIndex;
    do {
      i += by.sign;
      if (i < 0 || i >= visible.length) return;
    } while (visible[i].id == other);
    rightActive ? _right = visible[i].id : _left = visible[i].id;
    _syncCompare();
    notifyListeners();
    unawaited(_lookAtShown());
  }

  /// What a key or button marks: the selected photos in the grid, the one
  /// on the screen in the large view, the active side when comparing.
  List<Photo> get targets => switch (view) {
        PhotoView.grid => selectedPhotos,
        PhotoView.one || PhotoView.edit => [?current],
        PhotoView.compare => [?active],
      };

  // Rejects -------------------------------------------------------------------

  /// Every rejected photo of the open folder, also those the filter hides.
  List<Photo> get rejected =>
      [for (final f in photos) if (marksOf(f).rejected) f];

  Future<List<RecycleResult>> recycle(List<PhotoFile> files) async {
    _moving = true;
    final List<RecycleResult> results;
    try {
      results = await recyclePhotos(files, bin);
    } finally {
      _moving = false;
    }
    final n = results.where((r) => r.moved).length;
    if (n > 0) _moved = (n, marker.lastStep);
    await reload();
    return results;
  }

  // Closing -------------------------------------------------------------------

  /// Saves; true when everything is on the disk.
  Future<bool> finish() async {
    await _marking;
    await saver.flush();
    return saver.lastError == null;
  }

  void releaseLock() => _lock.release();

  @override
  void dispose() {
    _disposed = true;
    _nextLook?.cancel();
    _round++;
    marker.removeListener(_onMarks);
    BackgroundWork.instance.remove(_background);
    saver.dispose();
    people.dispose();
    thumbs.clear();
    reader.close();
    unawaited(engine.close());
    unawaited(_smallEngine.close());
    draft.dispose();
    _lock.release();
    super.dispose();
  }
}

/// Another ClipForge window has the Photos page open.
class PhotosOpenElsewhere implements Exception {
  const PhotosOpenElsewhere();
  @override
  String toString() => 'Photos is open in another ClipForge window. Close it '
      'there first, so that both do not change your marks at the same time.';
}
