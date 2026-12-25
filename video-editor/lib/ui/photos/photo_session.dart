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
  Future<void> openFolder(String path, {bool? subfolders}) async {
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
    if (folderProblem == null && !_disposed && identical(folder, next)) {
      marker.openedFolder(next);
    }
    unawaited(checkFolders());
  }

  /// Reads the open folder again.
  Future<void> reload() => _scan();

  Future<void> _scan() async {
    final f = folder;
    if (f == null) return;
    final round = ++_round;
    scanning = true;
    folderProblem = null;
    foundAgain = null;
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
      await Future.wait([
        for (final photo in all)
          for (final f in photo.files) reader.info(f, when: ReadWhen.later),
      ]);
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

  PhotoMarks marksOf(Photo photo) {
    final id = _of[photo.id];
    return (id == null ? null : marker.record(id)?.marks) ?? PhotoMarks.none;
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
          ? marksOf(photo).edit
          : PhotoEdit.none;

  /// Why [file] cannot be edited; null: it can, or that is not known yet
  /// ([check] finds out).
  String? cannotEdit(PhotoFile file) => PhotoEngine.available
      ? _cannot[file.stamp]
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
      mark(on, what,
          (m) => m.withEdit(change(m.edit).withLook(PhotoEngine.look)));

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
    if (photo == null || marksOf(photo).edit.isNone) return false;
    copied = marksOf(photo).edit;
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
      var e = m.edit.withLightOf(from);
      final to = sizes[photo.id];
      if (crop && !from.hasFrame) e = e.withoutFrame;
      if (to != null && was != null) e = e.withFrameOf(from, was: was, to: to);
      return m.withEdit(e.withLook(PhotoEngine.look));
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
    selected = {_current!};
    view = PhotoView.edit;
    notifyListeners();
  }

  void undo() => marker.undo();
  void redo() => marker.redo();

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
  }

  void showOne([Photo? photo]) {
    if (photo != null) _select(photo);
    if (current == null) return;
    selected = {_current!};
    view = PhotoView.one;
    notifyListeners();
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
    final results = await recyclePhotos(files, bin);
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
