import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppExitResponse, ImageDescriptor, ImmutableBuffer;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/photos/photo_edit.dart';
import '../../core/photos/photo_filter.dart';
import '../../core/photos/photo_library.dart';
import '../../core/photos/photo_scan.dart';
import '../../media/photos/photo_engine.dart';
import '../../media/photos/photo_save.dart';
import '../../media/photos/photo_sources.dart';
import '../app_menu.dart' show MenuNode, appMenu;
import '../help/help_screen.dart';
import '../help/tour.dart';
import '../help/tour_photos.dart' show kTourPhotosFolder;
import '../publish_service.dart';
import '../services.dart';
import '../theme.dart';
import 'photo_bars.dart';
import 'photo_cropper.dart';
import 'photo_edit_panel.dart';
import 'photo_local.dart';
import 'photo_grid.dart';
import 'photo_hdr.dart';
import 'photo_menu.dart';
import 'photo_pane.dart';
import 'photo_pictures.dart';
import 'photo_rejects_dialog.dart';
import 'photo_save_dialog.dart';
import 'photo_session.dart';
import 'photo_to_video.dart';

/// Memory for decoded pictures while the Photos page is open (the app's
/// usual 100 MB hold only one or two large photos).
const String kChoosePhotoFolder = 'Choose a folder with photos';
const int kPhotoMemoryBytes = 500 * 1024 * 1024;

/// The Photos page: choose the best pictures of a shoot (phase 1) and edit
/// the JPEGs (phase 2).
///
/// It is left with a [PhotosForVideo] (photos were put in a video), an
/// [EditedForVideo] ([edit] got other edits), or nothing.
class PhotosScreen extends ConsumerStatefulWidget {
  const PhotosScreen(
      {super.key, this.onSharp, this.folder, this.edit, this.inVideo = false,
      this.tourDir});

  /// The folder to open; null: the one of last time.
  final String? folder;

  /// "Edit in Photos": a photo of the open video.
  final PhotoOfVideo? edit;

  /// It was opened from a video, which waits behind it.
  final bool inVideo;

  /// The tour: a folder with sample photos and data of its own, so that
  /// nothing of it stays.
  final String? tourDir;

  /// Tests: a large picture is on the screen.
  final void Function(PhotoFile file)? onSharp;

  @override
  ConsumerState<PhotosScreen> createState() => PhotosScreenState();
}

class PhotosScreenState extends ConsumerState<PhotosScreen> {
  PhotoSession? session;
  Object? _error;
  int _columns = 1;
  bool _leaving = false;
  final FocusNode _focus = FocusNode(debugLabel: 'photos');
  late final AppLifecycleListener _exit;
  late final int _memoryBefore;

  /// One for both panes while they move together.
  final PhotoZoom _zoom = PhotoZoom(), _zoomRight = PhotoZoom();
  bool _together = true;

  /// The edit view: the crop is open, or the photo is shown unedited.
  bool _cropping = false, _before = false;
  final CropTool _tool = CropTool();
  final LocalTool _local = LocalTool();
  String? _localFor;
  String? _edited;
  Timer? _ahead;
  String? _aheadFor;

  late final TourController _tour = ref.read(tourControllerProvider);
  late final TourEditorHooks _tourHooks = TourEditorHooks(close: () async {
    await session?.saver.flush();
    if (mounted) _go();
  });

  /// A step of the tour here, or a tour was asked for: it starts on the
  /// start page, so this one is left.
  void _onTour() {
    if (!mounted) return;
    if (widget.tourDir == null) {
      if (_tour.startRequested) _leave();
      return;
    }
    final s = session, step = _tour.step;
    if (s == null || s.photos.isEmpty || step == null || !step.inEditor) return;
    if (step.setup == TourSetup.allPhotos && s.view != PhotoView.grid) {
      s.showGrid();
    } else if (step.setup == TourSetup.editPhoto && s.view != PhotoView.edit) {
      s.showEdit();
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.tourDir != null) _tour.attachEditor(_tourHooks);
    _tour.addListener(_onTour);
    _exit = AppLifecycleListener(
      onExitRequested: () async => await _mayClose() && await _readyToLeave()
          ? AppExitResponse.exit
          : AppExitResponse.cancel,
      // Back from another window: were files moved there?
      onResume: () => session?.lookAgain(),
    );
    final memory = PaintingBinding.instance.imageCache;
    _memoryBefore = memory.maximumSizeBytes;
    memory.maximumSizeBytes = kPhotoMemoryBytes;
    FocusManager.instance.addListener(_keepKeys);
    _open();
  }

  /// The keys go to nobody (a typed number was finished): the page takes
  /// them back.
  void _keepKeys() {
    final now = FocusManager.instance.primaryFocus;
    if (now is FocusScopeNode && now == _focus.enclosingScope) {
      _focus.requestFocus();
    }
  }

  Future<void> _open() async {
    try {
      final s = await PhotoSession.open(
        dataDir: _tourData('data') ?? await ref.read(photoDataDirProvider)(),
        cacheDir: _tourData('cache') ?? await ref.read(photoCacheDirProvider)(),
        facesDir: _tourData('faces') ?? await ref.read(photoFacesDirProvider)(),
        bin: ref.read(recycleBinProvider),
      );
      if (!mounted) {
        s.dispose();
        return;
      }
      s
        ..addListener(_changed)
        ..onSay = _say;
      setState(() {
        session = s;
        _error = null;
      });
      final asked = widget.folder;
      final edit = widget.edit;
      if (asked != null) return await s.openFolder(asked);
      if (widget.tourDir case final dir?) {
        await s.openFolder(p.join(dir, kTourPhotosFolder));
        return _onTour();
      }
      if (edit != null) {
        await s.openFolder(p.dirname(edit.path), remember: false);
        if (!mounted) return;
        final photo = _asked(s);
        if (photo == null) {
          return _say('"${p.basename(edit.path)}" is not there any more.');
        }
        return s.showEdit(photo);
      }
      await s.checkFolders();
      // The folder of last time, when it is still there.
      final last = s.marker.folders.firstOrNull;
      if (mounted && last != null && s.folder == null &&
          !s.lostFolders.contains(last.path)) {
        await s.openFolder(last.path);
      }
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  String? _tourData(String name) =>
      widget.tourDir == null ? null : p.join(widget.tourDir!, name);

  /// The photo of the video that is edited.
  Photo? _asked(PhotoSession s) => s.photos
      .where((f) => f.files.any((x) => p.equals(x.path, widget.edit!.path)))
      .firstOrNull;

  String get _back => widget.inVideo ? 'Back to the video' : 'Back to the start page';

  void _changed() {
    if (!mounted) return;
    setState(() {
      if (session?.view != PhotoView.edit) {
        _cropping = _before = false;
        _local.page = null;
      }
      // What was chosen belongs to the photo before.
      if (_localFor != session?.current?.id) {
        _localFor = session?.current?.id;
        _local.forget();
      }
    });
    // A drag that another photo came in between of is dropped.
    final now = session?.view == PhotoView.edit ? session?.current?.id : null;
    if (now != _edited) session?.draft.value = null;
    _edited = now;
  }

  @override
  void dispose() {
    appMenu.detachPhotos(this);
    _tour.removeListener(_onTour);
    _tour.detachEditor(_tourHooks);
    FocusManager.instance.removeListener(_keepKeys);
    _exit.dispose();
    _ahead?.cancel();
    session?.removeListener(_changed);
    session?.dispose();
    _focus.dispose();
    _zoom.dispose();
    _zoomRight.dispose();
    _tool.dispose();
    _local.dispose();
    PaintingBinding.instance.imageCache
      ..maximumSizeBytes = _memoryBefore
      ..clear();
    super.dispose();
  }

  /// The app is asked to close: not in the middle of saving photos without
  /// a question.
  Future<bool> _mayClose() async {
    if (!await SavingPhotosState.mayClose()) return false;
    // It takes back what it began.
    await _video?.timeout(const Duration(seconds: 2), onTimeout: () {});
    return true;
  }

  Future<void>? _video;

  /// Saves; asks only when marks would be lost.
  Future<bool> _readyToLeave() async {
    final s = session;
    if (s == null || await s.finish()) {
      // dispose() may not run when the app quits.
      s?.releaseLock();
      return true;
    }
    if (!mounted) return true;
    final leave = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Your last marks are not saved'),
        content: Text('ClipForge could not write them (${s.saver.lastError}). '
            'Is the disk full?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Leave without them')),
          FilledButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Stay')),
        ],
      ),
    );
    return leave ?? false;
  }

  Future<void> _leave() async {
    if (_leaving) return;
    _leaving = true;
    try {
      final (stay, edited) = await _editedForVideo();
      if (!stay && await _readyToLeave() && mounted) _go(edited);
    } finally {
      _leaving = false;
    }
  }

  /// "Edit in Photos": a new copy for the video when the photo has other
  /// edits now than the one that is there. True: it was stopped, so stay.
  Future<(bool, EditedForVideo?)> _editedForVideo() async {
    final s = session, asked = widget.edit;
    if (s == null || asked == null) return (false, null);
    final photo = _asked(s);
    if (photo == null || s.draft.value != null) return (false, null);
    final edit = s.editsOf(photo);
    if (jsonEncode(edit.toJson()) == jsonEncode(asked.madeWith.toJson())) {
      return (false, null);
    }
    await Directory(asked.dir).create(recursive: true);
    if (!mounted) return (true, null);
    final result = await showDialog<SavedPhotos>(
        context: context,
        barrierDismissible: false,
        builder: (_) => SavingPhotos(
            photos: [PhotoToSave(s.fileOf(photo), edit)],
            dir: asked.dir,
            size: PhotoSize.video,
            idle: [s.engine]));
    if (result == null || result.stopped || !mounted) return (true, null);
    if (result.saved.isEmpty) {
      await showDialog<void>(
          context: context,
          builder: (_) => SavedPhotosNote(
              result: result, of: 1, system: ref.read(publishServiceProvider)));
      return (false, null);
    }
    await notePhotoSources(asked.dir, result);
    final file = result.saved.single;
    final size = await _sizeOf(file);
    return (false, EditedForVideo(file, size.$1, size.$2));
  }

  static Future<(int, int)> _sizeOf(String path) async {
    final data = await ImmutableBuffer.fromFilePath(path);
    final picture = await ImageDescriptor.encoded(data);
    final size = (picture.width, picture.height);
    picture.dispose();
    data.dispose();
    return size;
  }

  bool _gone = false;

  /// Back to where it was opened; the menus of that page come back at once.
  void _go([Object? result]) {
    _gone = true;
    appMenu.detachPhotos(this);
    Navigator.of(context).pop(result);
  }

  void _say(String text) {
    if (mounted) sayInPhotos(context, text);
  }

  Future<void> _chooseFolder() async {
    final path = await ref.read(publishServiceProvider).chooseFolder(
        title: kChoosePhotoFolder);
    if (path != null) await session?.openFolder(path);
    _focus.requestFocus();
  }

  /// A folder that was moved: where is it now?
  Future<void> _find(PhotoFolder old, [String? now]) async {
    final path = now ??
        await ref.read(publishServiceProvider).chooseFolder(
            title: 'Where is "${folderName(old.path)}" now?');
    final s = session;
    if (path == null || s == null) return;
    final (found, had) = await s.relocate(old, path);
    if (s.folderProblem != null) return;
    _say(had == 0
        ? 'No photo of "${folderName(old.path)}" had marks.'
        : found == 0
            ? 'None of the ${photoCount(had)} with marks is in this folder. '
                'The marks are kept; try another folder.'
            : found == had
                ? 'All marks are back: ${photoCount(found)} found again.'
                : '${photoCount(found)} of $had found again. The marks of '
                    'the others are kept.');
    _focus.requestFocus();
  }

  // Keys ------------------------------------------------------------------------

  static const _digits = [
    [PhysicalKeyboardKey.digit0, PhysicalKeyboardKey.numpad0],
    [PhysicalKeyboardKey.digit1, PhysicalKeyboardKey.numpad1],
    [PhysicalKeyboardKey.digit2, PhysicalKeyboardKey.numpad2],
    [PhysicalKeyboardKey.digit3, PhysicalKeyboardKey.numpad3],
    [PhysicalKeyboardKey.digit4, PhysicalKeyboardKey.numpad4],
    [PhysicalKeyboardKey.digit5, PhysicalKeyboardKey.numpad5],
  ];

  /// Letters and digits go by their place on the keyboard, so that they
  /// work the same with a Russian or Hebrew layout.
  KeyEventResult _key(FocusNode node, KeyEvent e) {
    final s = session;
    if (s == null || e is KeyUpEvent) return KeyEventResult.ignored;
    // A number is typed.
    if (FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<EditableText>() !=
        null) {
      if (e.logicalKey != LogicalKeyboardKey.escape) {
        return KeyEventResult.ignored;
      }
      FocusManager.instance.primaryFocus?.unfocus();
      return KeyEventResult.handled;
    }
    final editing = s.view == PhotoView.edit;
    // Not in the middle of a drag.
    if (editing && s.draft.value != null) return KeyEventResult.handled;
    final keys = HardwareKeyboard.instance;
    final ctrl = keys.isControlPressed || keys.isMetaPressed;
    final shift = keys.isShiftPressed;
    final physical = e.physicalKey, logical = e.logicalKey;
    final grid = s.view == PhotoView.grid;
    final local = editing && _local.page != null && s.current != null;

    // Holding an arrow key goes on; holding any other key does it once.
    final by = switch (logical) {
      LogicalKeyboardKey.arrowRight => 1,
      LogicalKeyboardKey.arrowLeft => -1,
      LogicalKeyboardKey.arrowDown => grid ? _columns : 1,
      LogicalKeyboardKey.arrowUp => grid ? -_columns : -1,
      LogicalKeyboardKey.pageDown => grid ? _columns * 3 : 1,
      LogicalKeyboardKey.pageUp => grid ? -_columns * 3 : -1,
      LogicalKeyboardKey.home => -s.photos.length,
      LogicalKeyboardKey.end => s.photos.length,
      _ => 0,
    };
    if (by != 0) {
      if (keys.isAltPressed || ctrl) return KeyEventResult.ignored;
      s.step(by, range: grid && shift);
      return KeyEventResult.handled;
    }
    if (e is KeyRepeatEvent) return KeyEventResult.handled;
    if (keys.isAltPressed) return KeyEventResult.ignored;

    if (ctrl) {
      if (physical == PhysicalKeyboardKey.keyZ) {
        shift ? s.redo() : s.undo();
      } else if (physical == PhysicalKeyboardKey.keyY) {
        s.redo();
      } else if (physical == PhysicalKeyboardKey.keyA && grid) {
        s.selectAll();
      } else if (physical == PhysicalKeyboardKey.keyC) {
        unawaited(copyEdits(s, _say));
      } else if (physical == PhysicalKeyboardKey.keyV) {
        unawaited(pasteEdits(s, _say, crop: shift));
      } else if (physical == PhysicalKeyboardKey.keyO) {
        unawaited(_chooseFolder());
      } else if (physical == PhysicalKeyboardKey.keyS) {
        unawaited(_save());
      } else {
        return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    }
    final stars = _digits.indexWhere((d) => d.contains(physical));
    if (stars >= 0) {
      unawaited(setStars(s, stars));
    } else if (physical == PhysicalKeyboardKey.keyX) {
      unawaited(setRejected(s, true));
    } else if (physical == PhysicalKeyboardKey.keyU) {
      unawaited(setRejected(s, false));
    } else if (physical == PhysicalKeyboardKey.keyC) {
      s.compare();
    } else if (physical == PhysicalKeyboardKey.keyE) {
      editing ? s.showOne() : s.showEdit();
    } else if (physical == PhysicalKeyboardKey.keyR && editing) {
      _crop(!_cropping);
    } else if (physical == PhysicalKeyboardKey.keyM && editing) {
      _openLocal(_local.page == LocalPage.areas ? null : LocalPage.areas);
    } else if (physical == PhysicalKeyboardKey.keyH && editing) {
      _openLocal(_local.page == LocalPage.spots ? null : LocalPage.spots);
    } else if (local && physical == PhysicalKeyboardKey.bracketLeft) {
      _local.resize(false);
    } else if (local && physical == PhysicalKeyboardKey.bracketRight) {
      _local.resize(true);
    } else if (local && physical == PhysicalKeyboardKey.keyO) {
      final a = s.editsOf(s.current!).area(_local.area);
      if (a != null) {
        _local.set(() => _local.red = !(_local.red ?? a.values.isEmpty));
      }
    } else if (local &&
        (logical == LogicalKeyboardKey.delete ||
            logical == LogicalKeyboardKey.backspace)) {
      LocalWork(s, s.current!, _local, _say).remove();
    } else if (local && logical == LogicalKeyboardKey.space) {
      // Held: the mouse moves the photo.
    } else if (physical == PhysicalKeyboardKey.keyB && editing) {
      if (!_cropping) setState(() => _before = !_before);
    } else if (physical == PhysicalKeyboardKey.keyR && !grid) {
      s.togglePair();
    } else if (physical == PhysicalKeyboardKey.keyZ && !grid) {
      _toggleZoom();
    } else if (logical == LogicalKeyboardKey.enter ||
        logical == LogicalKeyboardKey.numpadEnter) {
      _cropping && editing
          ? _crop(false)
          : local
              ? _openLocal(null)
              : grid
              ? s.showOne()
              : s.showGrid();
    } else if (logical == LogicalKeyboardKey.tab &&
        s.view == PhotoView.compare) {
      s.activate(right: !s.rightActive);
    } else if (logical == LogicalKeyboardKey.escape) {
      _cropping && editing
          ? _crop(false)
          : local
              ? _escapeLocal()
              : grid || editing && widget.edit != null
              ? unawaited(_leave())
              : s.showGrid();
    } else if (logical == LogicalKeyboardKey.f5) {
      unawaited(s.reload());
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  /// First lets go of what is chosen, then closes the tool.
  void _escapeLocal() {
    if (_local.making != null || _local.area != null || _local.spot != null) {
      _local.set(_local.forget);
    } else {
      _openLocal(null);
    }
  }

  bool get _canEdit {
    final s = session, photo = s?.current;
    return photo != null && s!.cannotEdit(s.fileOf(photo)) == null;
  }

  void _openLocal(LocalPage? page) {
    if (page != null && !_canEdit) return;
    setState(() {
      _cropping = _before = false;
      _local.open(page);
    });
    _focus.requestFocus();
  }

  void _crop(bool on) {
    if (on && !_canEdit) return;
    setState(() {
      _cropping = on;
      _before = false;
      _local.open(null);
      _tool.lock = null;
    });
    _zoom.fit();
    _focus.requestFocus();
  }

  Future<void> _save() async {
    final s = session;
    if (s == null) return;
    await saveAsJpeg(context, s, ref.read(publishServiceProvider));
    _focus.requestFocus();
  }

  /// The start page then opens the video.
  Future<void> _toVideo() => _video = _putInVideo();
  Future<void> _putInVideo() async {
    final s = session;
    if (s == null) return;
    PhotosForVideo? video;
    try {
      final store = await ref.read(projectStoreProvider.future);
      if (!mounted) return;
      video = await photosToVideo(
          context, s, store, ref.read(publishServiceProvider));
    } catch (e) {
      _say('The photos could not be put in a video ($e).');
    }
    if (video == null) return _focus.requestFocus();
    if (await _readyToLeave() && mounted) _go(video);
  }

  Future<void> _hdr() async {
    final s = session;
    if (s == null) return;
    await makeHdr(context, s, ref.read(publishServiceProvider), _say);
    _focus.requestFocus();
  }

  void _toggleZoom() {
    if (_cropping && session?.view == PhotoView.edit) return;
    final z = _together || !(session?.rightActive ?? false) ? _zoom : _zoomRight;
    z.scale > 1 ? z.fit() : z.set(3, z.center);
  }

  // Getting the next pictures ready ------------------------------------------------

  void _sharp(PhotoFile file) {
    widget.onSharp?.call(file);
    final s = session;
    if (s == null || s.view == PhotoView.grid) return;
    final at = s.currentIndex;
    if (at < 0 || _aheadFor == s.current?.id) return;
    _aheadFor = s.current?.id;
    _ahead?.cancel();
    // A moment later: somebody who holds the arrow key passes by.
    _ahead = Timer(const Duration(milliseconds: 30), () {
      if (!mounted) return;
      final pair = s.showPair && s.view == PhotoView.one;
      final side = PhotoPane.sideFor(_room ?? MediaQuery.sizeOf(context),
          MediaQuery.devicePixelRatioOf(context));
      for (final i in [at + 1, at - 1, at + 2]) {
        if (i < 0 || i >= s.visible.length) continue;
        final photo = s.visible[i];
        for (final f in pair ? photo.files : [_shown(photo)]) {
          if (!s.editOf(photo, f).isNone) continue;
          precacheImage(PhotoImage(s.reader, f, side: side), context,
              onError: (_, _) {});
        }
      }
    });
  }

  /// The room of one pane as it was laid out last.
  Size? _room;

  /// The file the large view shows: the one picked for editing, else the
  /// JPEG.
  PhotoFile _shown(Photo photo) => session!.fileOf(photo);

  // The menu bar ------------------------------------------------------------------

  /// Not while a question or another page is in front.
  VoidCallback _ifFront(VoidCallback run) => () {
        if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? true)) return;
        // Not in the middle of a drag.
        if (session?.draft.value != null) return;
        run();
      };

  MenuNode _guarded(MenuNode n) => n.divider || n.onSelected == null
      ? n
      : MenuNode.item(n.label,
          id: n.id,
          shortcut: n.shortcut,
          checked: n.checked,
          onSelected: _ifFront(n.onSelected!));

  /// Opens the edit view first when it is not there.
  void _editing(VoidCallback then) {
    final s = session;
    if (s == null) return;
    if (s.view != PhotoView.edit) s.showEdit();
    if (s.view == PhotoView.edit) then();
  }

  void _recipe(AreaRecipe r) => _editing(() {
        final s = session!, photo = s.current!;
        _openLocal(LocalPage.areas);
        if (_local.page == LocalPage.areas) {
          LocalWork(s, photo, _local, _say).startOrChoose(r);
        }
      });

  void _tellMenus() => appMenu.attachPhotos(this, [
        for (final m in photoMenus(
            session,
            PhotoMenuDoes(
              openFolder: _chooseFolder,
              save: _save,
              video: _toVideo,
              hdr: _hdr,
              moveRejects: _moveRejects,
              leave: _leave,
              copy: () => copyEdits(session!, _say),
              paste: ({crop = false}) =>
                  pasteEdits(session!, _say, crop: crop),
              crop: () => _editing(() => _crop(true)),
              parts: () => _editing(() => _openLocal(LocalPage.areas)),
              spots: () => _editing(() => _openLocal(LocalPage.spots)),
              recipe: _recipe,
              before: () {
                if (!_cropping) setState(() => _before = !_before);
              },
              zoom: _toggleZoom,
              keywords: () => showKeywords(context, session!),
            ), back: _back))
          MenuNode.submenu(m.label, [for (final n in m.children!) _guarded(n)]),
      ]);

  Future<void> _moveRejects() async {
    final s = session;
    if (s == null) return;
    await moveRejects(context, s);
    _focus.requestFocus();
  }

  // Building ----------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final s = session;
    if (!_gone) _tellMenus();
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _leave();
      },
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _key,
        child: Scaffold(
          key: const ValueKey('photos-screen'),
          body: SafeArea(
            bottom: false,
            child: Column(children: [
              _top(s),
              if (s != null) ..._notes(s),
              Expanded(
                child: s == null
                    ? _error == null
                        ? const Center(child: CircularProgressIndicator())
                        : _message(Icons.error_outline,
                            'Photos cannot be opened', '$_error',
                            FilledButton(
                                onPressed: () {
                                  setState(() => _error = null);
                                  _open();
                                },
                                child: const Text('Try again')))
                    : switch (s.view) {
                        PhotoView.grid => TourAnchor(id: TourIds.photosGrid, child: _grid(s)),
                        PhotoView.one => _one(s),
                        PhotoView.compare => _compare(s),
                        PhotoView.edit => _edit(s),
                      },
              ),
            ]),
          ),
          // Here, and not in the column, so that messages stay above it.
          bottomNavigationBar: s == null || s.photos.isEmpty
              ? null
              : SafeArea(
                  top: false,
                  child: TourAnchor(id: TourIds.photosMarks, child: PhotoMarkBar(
                      session: s,
                      onEdit: s.showEdit,
                      onSave: _save,
                      onVideo: _toVideo,
                      onHdr: _hdr,
                      onSay: _say,
                      // Over a large picture they are at the top: a second row
                      // here for some photos would make the picture jump.
                      trailing:
                          s.view == PhotoView.grid ? _trailing(s) : const [])),
                ),
        ),
      ),
    );
  }

  Widget _top(PhotoSession? s) {
    final folder = s?.folder;
    final m = s?.marker;
    // "Edit in Photos" goes straight back to the video.
    final grid = s == null || s.view == PhotoView.grid ||
        widget.edit != null && s.view == PhotoView.edit;
    final all_ = s == null || s.view == PhotoView.grid;
    final shown = s?.visible.length ?? 0, all = s?.photos.length ?? 0;
    return SizedBox(
      height: 52,
      child: Row(children: [
        const SizedBox(width: 4),
        IconButton(
          key: const ValueKey('photos-back'),
          tooltip: grid ? _back : 'Back to all photos (Esc)',
          icon: Icon(Icons.arrow_back,
              semanticLabel: grid ? _back : 'Back to all photos'),
          onPressed: grid ? _leave : s.showGrid,
        ),
        const SizedBox(width: 4),
        Expanded(
          child: Row(children: [
        Flexible(
          child: Text(
            all_
                ? folder == null
                    ? 'Photos'
                    : 'Photos · ${folderName(folder.path)}'
                : s.view == PhotoView.compare
                    ? 'Compare'
                    : s.current?.title ?? '',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        const SizedBox(width: 12),
        if (folder != null)
          Text(
            key: const ValueKey('photos-count'),
            s!.scanning
                ? 'Reading…'
                : s.view == PhotoView.one || s.view == PhotoView.edit
                    ? '${s.currentIndex + 1} of $shown'
                    : s.view == PhotoView.compare
                        ? ''
                        : shown == all
                            ? photoCount(all)
                            : '$shown of ${photoCount(all)}',
            style: const TextStyle(color: AppColors.textDim),
          ),
          ]),
        ),
        const SizedBox(width: 8),
        if (!all_) ..._trailing(s),
        if (m != null) ...[
          IconButton(
            key: const ValueKey('photos-undo'),
            tooltip: undoTip('Undo', m.undoName, 'Ctrl+Z'),
            icon: const Icon(Icons.undo, semanticLabel: 'Undo'),
            onPressed: m.canUndo ? s!.undo : null,
          ),
          IconButton(
            key: const ValueKey('photos-redo'),
            tooltip: undoTip('Redo', m.redoName, 'Ctrl+Y'),
            icon: const Icon(Icons.redo, semanticLabel: 'Redo'),
            onPressed: m.canRedo ? s!.redo : null,
          ),
          if (all_) ...[
            const SizedBox(width: 8),
            if (folder != null) ...[
              Tooltip(
                message: 'Also show the photos in the folders inside this one',
                child: Row(children: [
                  Checkbox(
                    key: const ValueKey('photos-subfolders'),
                    value: folder.subfolders,
                    onChanged: s!.scanning
                        ? null
                        : (v) => s.openFolder(folder.path, subfolders: v),
                  ),
                  const Text('Subfolders'),
                ]),
              ),
              IconButton(
                tooltip: 'Read the folder again (F5)',
                icon: const Icon(Icons.refresh,
                    semanticLabel: 'Read the folder again'),
                onPressed: s.scanning ? null : s.reload,
              ),
            ],
            const SizedBox(width: 4),
            FilledButton.icon(
              key: const ValueKey('photos-open-folder'),
              onPressed: _chooseFolder,
              icon: const Icon(Icons.folder_open, size: 18),
              label: const Text('Open photo folder'),
            ),
          ],
        ],
        if (widget.inVideo) ...[
          const SizedBox(width: 8),
          FilledButton.icon(
            key: const ValueKey('photos-to-video'),
            onPressed: _leave,
            icon: const Icon(Icons.movie_outlined, size: 18),
            label: const Text('Back to the video'),
          ),
        ],
        IconButton(
          tooltip: 'Help',
          icon: const Icon(Icons.help_outline, semanticLabel: 'Help'),
          onPressed: () => showHelpArticle(context, 'photos'),
        ),
        const SizedBox(width: 8),
      ]),
    );
  }

  /// Lines above the photos that need an answer.
  List<Widget> _notes(PhotoSession s) {
    final again = s.foundAgain;
    return [
      if (s.saver.lastError != null)
        _Note(
          key: const ValueKey('photos-not-saved'),
          danger: true,
          text: 'Your last marks are not saved yet. Is the disk full?',
          action: 'Try again',
          onAction: s.saver.flush,
        ),
      if (s.note != null)
        _Note(text: s.note!, action: 'OK', onAction: s.closeNote),
      if (again != null)
        _Note(
          key: const ValueKey('photos-found-again'),
          text: 'These look like the photos of "${folderName(again.path)}", '
              'which is not where it was. Bring your marks here?',
          action: 'Yes, bring them',
          onAction: () => _find(again, s.folder!.path),
        ),
      if (s.unreadableFolders > 0)
        _Note(
          text: s.unreadableFolders == 1
              ? 'One folder inside could not be opened.'
              : '${s.unreadableFolders} folders inside could not be opened.',
        ),
      if (s.checkingMarks)
        const _Note(text: 'Looking for the marks of moved or renamed photos…'),
    ];
  }

  Widget _grid(PhotoSession s) {
    final Widget middle;
    if (s.folderProblem != null) {
      final folder = s.folder!;
      middle = _message(
        Icons.folder_off_outlined,
        '"${folderName(folder.path)}" is not there',
        '${s.folderProblem}\nYour marks are safe.',
        Wrap(spacing: 8, children: [
          OutlinedButton(onPressed: s.reload, child: const Text('Try again')),
          FilledButton(
              onPressed: () => _find(folder),
              child: const Text('Show me where it is now')),
        ]),
      );
    } else if (s.folder == null) {
      middle = _message(
        Icons.photo_library_outlined,
        'Choose and edit the pictures of a shoot',
        'Open a folder with photos. ClipForge only looks at them: your '
            'photos stay where they are and are never changed.',
        FilledButton.icon(
            onPressed: _chooseFolder,
            icon: const Icon(Icons.folder_open, size: 18),
            label: const Text('Open photo folder')),
      );
    } else if (s.scanning && s.photos.isEmpty) {
      middle = const Center(child: CircularProgressIndicator());
    } else if (s.photos.isEmpty) {
      middle = _message(
        Icons.image_not_supported_outlined,
        'No photos here',
        'There are no JPEG or NEF files right in this folder.'
            '${s.folder!.subfolders ? '' : ' They may be in a folder inside it: tick Subfolders at the top.'}',
        FilledButton(onPressed: _chooseFolder, child: const Text('Open another folder')),
      );
    } else if (s.visible.isEmpty) {
      middle = _message(
        Icons.filter_alt_off_outlined,
        'No photo fits',
        'None of the ${photoCount(s.photos.length)} fits what you chose to show.',
        FilledButton(
            onPressed: () => s.setFilter(const PhotoFilter()),
            child: const Text('Show all')),
      );
    } else {
      middle = PhotoGrid(session: s, onColumns: (n) => _columns = n);
    }
    return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SizedBox(
        width: 230,
        child: PhotoSidebar(
          session: s,
          onOpen: (f) {
            s.openFolder(f.path);
            _focus.requestFocus();
          },
          onFind: _find,
          onMoveRejects: _moveRejects,
        ),
      ),
      Expanded(
        child: Column(children: [
          if (s.photos.isNotEmpty)
            Align(
                alignment: Alignment.centerLeft,
                child: PhotoFilterBar(session: s)),
          Expanded(child: middle),
        ]),
      ),
    ]);
  }

  Widget _pane(PhotoSession s, Photo photo, PhotoFile file, PhotoZoom zoom) =>
      LayoutBuilder(builder: (context, box) {
        _room = box.biggest;
        final edit = s.editOf(photo, file);
        return PhotoPane(
          file: file,
          reader: s.reader,
          thumbs: s.thumbs,
          zoom: zoom,
          onSharp: _sharp,
          onFailed: s.failed,
          engine: edit.isNone ? null : s.engine,
          edit: edit,
        );
      });

  /// The photo with its sliders at the right.
  Widget _edit(PhotoSession s) {
    final photo = s.current;
    if (photo == null) return const SizedBox.shrink();
    final file = _shown(photo);
    unawaited(s.check(file));
    final can = s.cannotEdit(file) == null;
    return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Expanded(
        child: !can
            ? _pane(s, photo, file, _zoom)
            : ValueListenableBuilder(
                valueListenable: s.draft,
                builder: (context, draft, _) {
                  final edit = draft ?? s.editsOf(photo);
                  if (_cropping) {
                    return FutureBuilder(
                      key: ValueKey('crop ${file.stamp}'),
                      future: _frames[file.stamp] ??= s.frameOf(file),
                      builder: (context, size) => size.data == null
                          ? const ColoredBox(color: Colors.black)
                          : PhotoCropper(
                              file: file,
                              size: size.data!,
                              edit: edit,
                              engine: s.engine,
                              tool: _tool,
                              onChanged: (c) => s.draft.value = edit
                                  .withFrame(angle: edit.angle, crop: c)
                                  .withLook(PhotoEngine.look),
                              onCommit: () => s.commitDraft(photo, 'Crop'),
                              onClose: () => _crop(false),
                              onSharp: _sharp,
                            ),
                    );
                  }
                  final work = LocalWork(s, photo, _local, _say);
                  return Stack(fit: StackFit.expand, children: [
                    FutureBuilder(
                      future: _frames[file.stamp] ??= s.frameOf(file),
                      builder: (context, size) => ListenableBuilder(
                        listenable: _local,
                        builder: (context, _) => PhotoPane(
                      file: file,
                      reader: s.reader,
                      thumbs: s.thumbs,
                      zoom: _zoom,
                      onSharp: _sharp,
                      onFailed: s.failed,
                      engine: s.engine,
                      edit: _before ? PhotoEdit.none : edit,
                      live: draft != null,
                      show: !_before && _local.shownRed(edit)
                          ? _local.area!
                          : 0,
                      over: _before || _local.page == null || size.data == null
                          ? null
                          : LocalOverlay(
                              key: ValueKey('local ${file.stamp}'),
                              work: work,
                              size: size.data!,
                              edit: edit),
                        ),
                      ),
                    ),
                    if (_before)
                      const Align(
                        alignment: Alignment(0, -.95),
                        child: Chip(
                            key: ValueKey('edit-is-before'),
                            label: Text('Before: without your edits')),
                      ),
                  ]);
                },
              ),
      ),
      SizedBox(
        width: 272,
        child: TourAnchor(id: TourIds.photosPanel, child: PhotoEditPanel(
          key: ValueKey('edit-panel ${photo.id}'),
          session: s,
          photo: photo,
          cropping: _cropping && can,
          tool: _tool,
          local: LocalWork(s, photo, _local, _say),
          onLocal: _openLocal,
          onCropping: _crop,
          onSave: _save,
          onSay: _say,
        )),
      ),
    ]);
  }

  final Map<String, Future<PhotoFrame?>> _frames = {};

  Widget _one(PhotoSession s) {
    final photo = s.current;
    if (photo == null) return const SizedBox.shrink();
    if (s.hasEditsLeft(photo)) {
      return Column(children: [
        SizedBox(
            width: double.infinity,
            child: EditsLeftNote(session: s, photo: photo)),
        Expanded(child: _pane(s, photo, _shown(photo), _zoom)),
      ]);
    }
    if (!s.showPair || !photo.isPair) {
      return _pane(s, photo, _shown(photo), _zoom);
    }
    return Row(children: [
      for (final f in [photo.raw!, photo.jpeg!]) ...[
        if (f.kind == PhotoKind.jpeg) const SizedBox(width: 4),
        Expanded(
          child: Column(children: [
            Expanded(child: _pane(s, photo, f, _zoom)),
            _pick(s, photo, f.kind),
          ]),
        ),
      ],
    ]);
  }

  Widget _pick(PhotoSession s, Photo photo, PhotoKind kind) {
    final picked = s.fileOf(photo).kind == kind;
    return SizedBox(
      height: 44,
      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        Text(kindName(kind), style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(width: 12),
        FilterChip(
          key: ValueKey('pick-${kind.name}'),
          selected: picked,
          label: Text(picked ? 'This one is edited' : 'Edit this one'),
          onSelected: (v) => s.mark(
              [photo],
              'Edit the ${kindName(kind)}', (m) => m.withEditPick(kind)),
        ),
      ]),
    );
  }

  Widget _compare(PhotoSession s) => Row(children: [
        for (final right in [false, true]) ...[
          if (right) const SizedBox(width: 4),
          Expanded(
            child: Listener(
              onPointerDown: (_) => s.activate(right: right),
              child: Container(
                key: ValueKey(right ? 'compare-right' : 'compare-left'),
                decoration: BoxDecoration(
                    border: Border.all(
                        width: 2,
                        color: s.rightActive == right
                            ? AppColors.accent
                            : Colors.transparent)),
                child: () {
                  final photo = right ? s.right : s.left;
                  if (photo == null) return const SizedBox.shrink();
                  final m = s.marksOf(photo);
                  return Column(children: [
                    Expanded(
                        child: _pane(s, photo, _shown(photo),
                            right && !_together ? _zoomRight : _zoom)),
                    SizedBox(
                      height: 32,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(photo.title),
                          const SizedBox(width: 10),
                          for (var i = 0; i < m.stars; i++)
                            const Icon(Icons.star, size: 15, color: kStarColor),
                          if (m.color != null) ColorDot(m.color!, on: false),
                          if (m.rejected)
                            const Icon(Icons.close,
                                size: 18, color: AppColors.danger,
                                semanticLabel: 'Rejected'),
                        ],
                      ),
                    ),
                  ]);
                }(),
              ),
            ),
          ),
        ],
      ]);

  List<Widget> _trailing(PhotoSession s) {
    final zoom = _together || !s.rightActive ? _zoom : _zoomRight;
    return [
      if (s.view != PhotoView.compare &&
          s.view != PhotoView.edit &&
          s.visible.length > 1)
        TextButton.icon(
          key: const ValueKey('photos-compare'),
          style: markButton,
          onPressed: s.current == null ? null : s.compare,
          icon: const Icon(Icons.compare, size: 18),
          label: const Text('Compare (C)'),
        ),
      if (s.view == PhotoView.edit) ...[
        FilterChip(
          key: const ValueKey('photos-before'),
          selected: _before,
          label: const Text('Before (B)'),
          onSelected:
              _cropping ? null : (v) => setState(() => _before = v),
        ),
        TextButton(
          key: const ValueKey('photos-edit-done'),
          onPressed: s.showOne,
          child: const Text('Close editing (E)'),
        ),
      // In the grid it is in the bar at the bottom.
      ] else if (s.view != PhotoView.grid)
        TextButton.icon(
          key: const ValueKey('photos-edit'),
          onPressed: s.current == null || !s.canShow(s.current!)
              ? null
              : s.showEdit,
          icon: const Icon(Icons.tune, size: 18),
          label: const Text('Edit (E)'),
        ),
      if (s.view == PhotoView.one && (s.current?.isPair ?? false))
        FilterChip(
          key: const ValueKey('photos-pair'),
          selected: s.showPair,
          label: const Text('RAW and JPEG (R)'),
          onSelected: (_) => s.togglePair(),
        ),
      if (s.view == PhotoView.compare)
        FilterChip(
          key: const ValueKey('photos-together'),
          selected: _together,
          label: const Text('Zoom and move together'),
          onSelected: (v) => setState(() {
            if (!v) _zoomRight.copy(_zoom);
            _together = v;
          }),
        ),
      if (s.view != PhotoView.grid && !_cropping)
        ListenableBuilder(
          listenable: zoom,
          builder: (_, _) => TextButton.icon(
            key: const ValueKey('photos-zoom'),
            onPressed: _toggleZoom,
            icon: Icon(zoom.scale > 1 ? Icons.zoom_out_map : Icons.zoom_in,
                size: 18),
            label: Text(zoom.scale > 1 ? 'Whole picture (Z)' : 'Zoom in (Z)'),
          ),
        ),
    ];
  }

  Widget _message(IconData icon, String title, String detail, Widget action) =>
      Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: 56, color: AppColors.textDim),
              const SizedBox(height: 16),
              Text(title,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              Text(detail,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: AppColors.textDim)),
              const SizedBox(height: 24),
              action,
            ]),
          ),
        ),
      );
}

class _Note extends StatelessWidget {
  const _Note({super.key, required this.text, this.action, this.onAction, this.danger = false});
  final String text;
  final String? action;
  final VoidCallback? onAction;
  final bool danger;
  @override
  Widget build(BuildContext context) => Container(
        color: danger ? AppColors.missing : AppColors.panelHigh,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        constraints: const BoxConstraints(minHeight: 36),
        child: Row(children: [
          Expanded(child: Text(text)),
          if (action != null)
            TextButton(onPressed: onAction, child: Text(action!)),
        ]),
      );
}
