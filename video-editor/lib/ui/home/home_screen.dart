import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/install_place.dart';
import '../../core/perf_log.dart';
import '../../core/photos/photo_library.dart';
import '../../core/photos/photo_scan.dart' show photoKindOf;
import '../../core/photos/photo_store.dart' show PhotoStore;
import '../../core/storage/project_store.dart';
import '../about.dart';
import '../app_menu.dart';
import '../app_prefs.dart';
import '../claude/claude_helper.dart';
import '../editor/editor_screen.dart';
import '../file_drop.dart';
import '../format.dart';
import '../feedback/feedback_screen.dart';
import '../help/help_screen.dart';
import '../help/tour.dart';
import '../help/whats_new.dart' show kChangelogAsset, kWhatsNewId;
import '../help/what_moved.dart';
import '../app_settings.dart';
import '../photos/photo_bars.dart' show folderName, photoCount;
import '../photos/photo_session.dart' show photoDataDirProvider, photosSupportedProvider;
import '../photos/photo_to_video.dart';
import '../photos/photos_screen.dart';
import '../publish_service.dart' show publishServiceProvider;
import '../settings/settings_screen.dart';
import '../help/tour_photos.dart';
import '../help/tour_sample.dart';
import '../services.dart';
import '../theme.dart';
import '../update/update_controller.dart';
import '../update/update_ui.dart';
import '../widgets.dart';
import 'home_extras.dart';

/// The release notes (CHANGELOG.md, bundled with the app).
final changelogProvider = Provider<Future<String> Function()>(
    (ref) => () => rootBundle.loadString(kChangelogAsset));

/// Today (tests give a fixed day, so the tip is known).
final todayProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// Macs: what to say about the place the app runs from; null elsewhere,
/// and when it is in an Applications folder.
final installAdviceProvider = Provider<InstallAdvice? Function()>((ref) => () {
      if (!Platform.isMacOS) return null;
      return macInstallAdvice(
        executable: Platform.resolvedExecutable,
        home: Platform.environment['HOME'],
        version: ref.read(buildInfoProvider).version,
      );
    });

/// The start page: photos, videos, and what was used last.
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  List<ProjectInfo>? _projects;
  List<DamagedProject> _damaged = const [];
  Object? _error;
  bool _busy = false;

  late final TourController _tour = ref.read(tourControllerProvider);
  late final TourHomeHooks _tourHooks = TourHomeHooks(
    makeSample: _makeTourSample,
    openSample: (kind, id) => kind == TourKind.photos
        ? _showPhotos(PhotosScreen(tourDir: id))
        : _open(id, tour: true),
    closeSample: _closeTourSample,
  );

  /// The menus while the start page is there (and nothing covers it).
  void _tellMenus() => appMenu.attachHome(
      this,
      HomeMenuActions(
        newProject: () {
          if (_inFront) _create();
        },
        openProjectFile: () {
          if (_inFront) _openFile();
        },
        openPhotoFolder: !_hasPhotos
            ? null
            : () {
                if (_inFront) _openPhotoFolder();
              },
        recent: _shown,
        showRecent: (r) => _settings.setRecent(r.name),
        tips: _settings.tips,
        showTips: _settings.setTips,
      ));

  /// The Photos page is part of the app on Windows and Macs, unless it is
  /// turned off in Settings.
  bool get _hasPhotos => _settings.photos && ref.read(photosSupportedProvider);

  RecentShown get _shown => !_hasPhotos
      ? RecentShown.all
      : RecentShown.values.asNameMap()[_settings.recent] ?? RecentShown.all;

  /// Photo folders that were opened, the last one first.
  List<PhotoFolder> _folders = const [];

  bool get _inFront =>
      mounted && !_busy && (ModalRoute.of(context)?.isCurrent ?? true);

  @override
  void initState() {
    super.initState();
    _tour.attachHome(_tourHooks);
    _tour.addListener(_onTour);
    // The app's media folder is tidied once per run of the app.
    _settings = ref.read(appSettingsProvider)..addListener(_onSettings);
    _tellMenus();
    _checkInstallPlace();
    _reload().then((_) {
      if (!mounted) return;
      _offerTour();
      final once = ref.read(oncePerRunProvider);
      if (once.mediaCleaned) return;
      once.mediaCleaned = true;
      _cleanMedia();
      _startUpdatesAndClaude();
    });
  }

  /// Once per run of the app: say how an update that just ran went, look
  /// for a newer version (quietly; at most once a day) and refresh the
  /// Claude helper in its per-user folder (computers).
  Future<void> _startUpdatesAndClaude() async {
    final updates = ref.read(updateControllerProvider);
    final claude = ref.read(claudeHelperProvider);
    // First, and not behind the update check or its windows (1.18: a Mac
    // still had the helper of the build before until the Connect page was
    // opened a second time). Unpacking runs on another isolate.
    unawaited(claude.installAtStart());
    try {
      await PerfLog.instance.track('start: update check', updates.onAppStart);
      if (updates.lastResult != null && mounted) {
        // The quiet "Updated to X" line on the list says it already.
        await _updatedKnown.future
            .timeout(const Duration(seconds: 2), onTimeout: () {});
        if (!mounted) return;
        await showUpdateOutcome(context, updates,
            quietSuccess: _updatedTo != null,
            whatsNew: () {
          _closeUpdatedLine();
          if (mounted) openHelp(context, articleId: kWhatsNewId);
        });
      }
      // Windows, once per version: the app runs from a folder an earlier
      // update unpacked into ("….update-new") - offer to tidy up.
      if (mounted) await offerTidyUp(context, updates);
    } catch (_) {
      // Updates are never in the way of using the app.
    }
  }

  late final AppSettings _settings;
  void _onSettings() {
    if (!mounted) return;
    _tellMenus();
    setState(() {});
  }

  @override
  void dispose() {
    _settings.removeListener(_onSettings);
    appMenu.detachHome(this);
    _tour.removeListener(_onTour);
    _tour.detachHome(_tourHooks);
    super.dispose();
  }

  // The tour ------------------------------------------------------------------

  /// The very first time the app opens: "Would you like a quick tour?".
  /// Asked once; either answer is remembered.
  Future<void> _offerTour() async {
    final prefs = ref.read(appPrefsProvider);
    final once = ref.read(oncePerRunProvider);
    if (once.tourOffered) return;
    once.tourOffered = true;
    bool answered;
    try {
      answered = await prefs.tourAnswered();
    } catch (_) {
      answered = true;
    }
    await _versionNotes(existingUser: answered);
    if (answered || !mounted || _tour.active) return;
    final kind = await showFirstLaunchOffer(context, photos: _hasPhotos);
    try {
      await prefs.setTourAnswered();
    } catch (_) {}
    if (!mounted) return;
    if (kind != null) {
      _startTour(kind);
    } else {
      _say('You can take the tour any time: tap ? (Help) at the top, then '
          '"Show the tour".');
    }
  }

  /// The version that just started is not the one that ran last: say so
  /// in one quiet line ("Updated to 1.15.0 · What's new"), and, the first
  /// time a version from 1.15 on runs after an older one, show "What
  /// moved" once. A first install sees neither.
  String? _updatedTo;

  /// Two or three lines about this version from the release notes, for
  /// the "What's new in (version)" card (empty: the notes have none).
  List<String> _highlights = const [];

  Future<void> _loadHighlights(String version) async {
    try {
      final notes = await ref.read(changelogProvider)();
      final lines = changelogHighlights(notes, version);
      if (mounted) setState(() => _highlights = lines);
    } catch (_) {
      // The card then shows without lines.
    }
  }

  /// Macs: the app does not run from an Applications folder (null: it
  /// does, or the line was closed).
  InstallAdvice? _advice;

  Future<void> _checkInstallPlace() async {
    try {
      final advice = ref.read(installAdviceProvider)();
      if (advice == null) return;
      if (await ref.read(appPrefsProvider).flag(kMoveToApplicationsSeenFlag)) {
        return;
      }
      if (mounted) setState(() => _advice = advice);
    } catch (_) {}
  }

  void _closeAdvice() {
    setState(() => _advice = null);
    ref
        .read(appPrefsProvider)
        .setFlag(kMoveToApplicationsSeenFlag)
        .catchError((Object _) {});
  }

  /// Done once it is known whether the "Updated to" line shows.
  final Completer<void> _updatedKnown = Completer<void>();

  Future<void> _versionNotes({required bool existingUser}) async {
    final prefs = ref.read(appPrefsProvider);
    final current = ref.read(buildInfoProvider).version;
    try {
      final previous = await prefs.text(kLastRunVersionText);
      if (previous != current) {
        await prefs.setText(kLastRunVersionText, current);
      }
      final updated = previous == null ? existingUser : previous != current;
      if (updated && await prefs.text(kUpdatedLineSeenText) != current) {
        if (mounted) setState(() => _updatedTo = current);
        unawaited(_loadHighlights(current));
      }
      if (!_updatedKnown.isCompleted) _updatedKnown.complete();
      // 1.17: I and O changed their meaning. Said once to people who come
      // from 1.15 / 1.16 on a computer; from older versions the bigger
      // "What moved" below has the same line.
      final keysSeen = await prefs.flag(kKeysMovedSeenFlag);
      if (!keysSeen) await prefs.setFlag(kKeysMovedSeenFlag);
      final movedSeen = await prefs.flag(kWhatMovedSeenFlag);
      if (!movedSeen) await prefs.setFlag(kWhatMovedSeenFlag);
      if (!existingUser || !mounted || _tour.active) return;
      if (!movedSeen && olderThan115(previous) && !olderThan115(current)) {
        await showWhatMoved(context);
        return;
      }
      if (!keysSeen &&
          previous != null &&
          olderThanMinor(previous, 17) &&
          !olderThanMinor(current, 17) &&
          MediaQuery.sizeOf(context).width >= 700) {
        await showKeysMoved(context);
      }
    } catch (_) {
      // Notes are never in the way of using the app.
    } finally {
      if (!_updatedKnown.isCompleted) _updatedKnown.complete();
    }
  }

  void _closeUpdatedLine() {
    final version = _updatedTo;
    if (version == null) return;
    setState(() => _updatedTo = null);
    ref
        .read(appPrefsProvider)
        .setText(kUpdatedLineSeenText, version)
        .catchError((Object _) {});
  }

  void _startTour(TourKind kind) {
    _tour.start(
      kind: kind,
      wide: MediaQuery.sizeOf(context).width >= kWideLayoutWidth,
      canDrop: ref.read(fileDropServiceProvider).supported,
    );
  }

  /// Help or the menu bar asked for the tour: start it once this screen is
  /// in front.
  Future<void> _onTour() async {
    if (!mounted || !_tour.startRequested || _busy) return;
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    if (!_tour.takeStartRequest()) return;
    final kind = !_hasPhotos
        ? TourKind.videos
        : _tour.requested ?? await askTourKind(context);
    if (kind != null && mounted) _startTour(kind);
  }

  Future<String?> _makeTourSample(TourKind kind) async {
    try {
      if (kind == TourKind.photos) return await ref.read(tourPhotosProvider)();
      final project = await ref.read(tourSampleProvider)(
          await _store, ref.read(documentServiceProvider));
      return project.id;
    } catch (e) {
      _say('The sample could not be made ($e).');
      return null;
    }
  }

  Future<void> _closeTourSample(TourKind kind, String id,
      {required bool keep}) async {
    if (kind == TourKind.photos) return deleteTourPhotos(id);
    if (!keep) {
      try {
        await (await _store).delete(id);
      } catch (_) {}
      await _cleanMedia();
    }
    await _reload();
    if (keep) _say('"$kTourSampleName" is in your projects to play with.');
  }

  /// Deletes the app's own copies of media that no project uses any more
  /// (see [cleanAppMedia]). Quietly: there is nothing for the user to do.
  Future<void> _cleanMedia() async {
    try {
      final store = await _store;
      await PerfLog.instance.track('start: tidy unused media',
          () => ref.read(mediaCleanupProvider)(store));
    } catch (_) {
      // Tidying up is best effort.
    }
  }

  Future<ProjectStore> get _store => ref.read(projectStoreProvider.future);

  Future<void> _reload() async {
    try {
      final store = await _store;
      var list =
          await PerfLog.instance.track('project list', () => store.list());
      list = await _withoutOldEmpty(store, list);
      final folders = await _photoFolders();
      var damaged = const <DamagedProject>[];
      try {
        damaged = await ref
            .read(damagedProjectsProvider)(store, {for (final p in list) p.id});
      } catch (_) {
        // The list of good projects is what matters.
      }
      if (!mounted) return;
      setState(() {
        _projects = list;
        _folders = folders;
        _damaged = damaged;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e);
    }
  }

  /// Videos nothing was ever put in are not kept. One of today can be open
  /// in another window of ClipForge or be waiting for Claude, so only older
  /// ones go, once per run of the app; see also [_open].
  Future<List<ProjectInfo>> _withoutOldEmpty(
      ProjectStore store, List<ProjectInfo> list) async {
    final once = ref.read(oncePerRunProvider);
    if (once.emptyRemoved) return list;
    once.emptyRemoved = true;
    final day = DateTime.now().subtract(const Duration(days: 1));
    final gone = <String>{};
    for (final p in list) {
      if (!p.empty || !p.updatedAt.isBefore(day)) continue;
      if (await _deleteIfEmpty(store, p.id)) gone.add(p.id);
    }
    return [for (final p in list) if (!gone.contains(p.id)) p];
  }

  Future<bool> _deleteIfEmpty(ProjectStore store, String id) async {
    try {
      if (!(await store.load(id)).hasNothing) return false;
      await store.delete(id);
      return true;
    } catch (_) {
      return false; // Then it stays.
    }
  }

  Future<List<PhotoFolder>> _photoFolders() async {
    if (!_hasPhotos) return const [];
    try {
      return await PhotoStore(await ref.read(photoDataDirProvider)()).folders();
    } catch (_) {
      return const [];
    }
  }

  /// Runs a store action, then refreshes; shows a message if it fails.
  Future<void> _run(String failure, Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (e) {
      _say('$failure ($e)');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    await _reload();
    // A project that was just made is open for as long as [action] runs: a
    // tour asked for in it could not start before now.
    _onTour();
  }

  Future<void> _open(String id,
      {FileDrop? drop,
      bool tour = false,
      bool created = false,
      EditorStart start = EditorStart.none}) async {
    final empty =
        created || (_projects?.any((p) => p.id == id && p.empty) ?? false);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
          builder: (_) => EditorScreen(
              projectId: id, initialDrop: drop, tour: tour, start: start)),
    );
    // Nothing was put in it: it is not kept.
    if (empty && !tour) {
      try {
        await _deleteIfEmpty(await _store, id);
      } catch (_) {}
    }
    await _reload();
    // A tour asked for while the editor was open starts now.
    _onTour();
  }

  /// Starts a new project and opens it; [drop]: files to put in it.
  Future<void> _create(
          {FileDrop? drop,
          EditorStart start = EditorStart.none,
          String kind = 'Video'}) =>
      _run('Could not create the project.', () async {
        final now = DateTime.now();
        final store = await _store;
        final name = await freeProjectName(
            store, '$kind ${formatDate(now).split(',').first}');
        final project = await store.create(name);
        if (mounted) await _open(project.id, drop: drop, created: true, start: start);
      });

  /// Comes back with a video when photos were put in one.
  Future<void> _showPhotos(PhotosScreen page) async {
    final back = await Navigator.of(context)
        .push(MaterialPageRoute<Object>(builder: (_) => page));
    if (!mounted) return;
    if (back is PhotosForVideo) {
      await _open(back.projectId, drop: back.drop);
    } else {
      await _reload();
      _onTour();
    }
  }

  Future<void> _openPhotoFolder() async {
    final path = await ref
        .read(publishServiceProvider)
        .chooseFolder(title: kChoosePhotoFolder);
    if (path != null && mounted) await _showPhotos(PhotosScreen(folder: path));
  }

  /// "Make a short": which video is it from? Then that
  /// project opens with "Make a short from here".
  Future<void> _startShort() async {
    final projects = _projects ?? const <ProjectInfo>[];
    final withVideo = [
      for (final p in projects)
        if (p.durationMs > 0) p,
    ];
    if (withVideo.isEmpty) {
      _say('A short is made from a video you already have here. Start '
          'with "New video", then come back to "Make a short".');
      return;
    }
    final chosen = withVideo.length == 1
        ? withVideo.single
        : await chooseVideoForShort(
            context, withVideo, ref.read(thumbnailsProvider));
    if (chosen == null || !mounted) return;
    await _open(chosen.id, start: EditorStart.short);
  }

  /// Files dragged onto the start page from the desktop: project files
  /// (.clipforge.zip) are opened as projects; videos, photos, music and
  /// subtitles start a new project that is opened with them in it, in the
  /// order they were dropped. Files that cannot be used are listed in the
  /// editor (or here, when nothing else came along).
  Future<void> _dropped(FileDrop drop) async {
    if (_busy) return;
    final sorted = SortedDrop(drop);
    for (final f in sorted.projects) {
      await _importBundle(f.path, f.name);
    }
    if (!mounted) return;
    if (sorted.hasEditable) {
      await _create(
          drop: FileDrop(
              files: [
                for (final f in drop.files)
                  if (dropKindOf(f.path) != DropKind.project) f,
              ],
              folders: drop.folders,
              globalPosition: drop.globalPosition));
      return;
    }
    final lines = sorted.unsupportedLines;
    if (lines.isNotEmpty) {
      await showDropProblems(
          context,
          lines.length == 1
              ? 'This file cannot be used'
              : 'These files cannot be used',
          lines,
          footer: 'Drop videos, photos or music to start a new video, or a '
              'project file (.clipforge.zip) to open it.');
    } else if (sorted.projects.isEmpty) {
      _say(drop.folders.isEmpty
          ? 'Nothing to add was found.'
          : 'No videos, photos or music were found directly inside '
              '${drop.folders.map((f) => '"$f"').join(', ')}.');
    }
  }

  Future<void> _rename(ProjectInfo info) async {
    final name = await promptText(context,
        title: 'Rename project', initial: info.name);
    if (name == null || name == info.name) return;
    String? given;
    await _run('Could not rename the project.', () async {
      final store = await _store;
      final project = await store.load(info.id);
      // Two projects with one name are hard to tell apart (also for
      // Claude): a taken name gets " (2)".
      given = await freeProjectName(store, name, exceptId: info.id);
      await store
          .save(project.copyWith(name: given, updatedAt: DateTime.now()));
    });
    if (given != null && given != name.trim()) {
      _say('Another project is already called "${name.trim()}", so this one '
          'is now "$given".');
    }
  }

  Future<void> _duplicate(ProjectInfo info) =>
      _run('Could not duplicate the project.',
          () async => (await _store).duplicate(info.id));

  void _say(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// Packs the project and its media into one file to carry to another
  /// device. On a computer the user chooses where it is saved; on a phone
  /// it goes to the share sheet.
  Future<void> _share(ProjectInfo info) async {
    final progress = ValueNotifier<double>(0);
    final documents = ref.read(documentServiceProvider);
    var dialogOpen = false;
    void closeProgress() {
      if (dialogOpen && mounted) {
        dialogOpen = false;
        Navigator.of(context, rootNavigator: true).pop();
      }
    }

    String? where;
    bool? shared;
    var skipped = const <String>[];
    await _run('Could not make the project file.', () async {
      try {
        final project = await (await _store).load(info.id);
        final name = '${safeFileName(info.name)}.clipforge.zip';
        Future<void> pack(String path) async {
          // The place is chosen; packing the media can take a while.
          if (mounted) {
            dialogOpen = true;
            _showProgress('Packing "${info.name}"…', progress);
          }
          skipped = await ref.read(projectBundlesProvider).exportBundle(
              project, path,
              onProgress: (f) => progress.value = f.clamp(0.0, 1.0));
          // The share sheet comes next (phones); it needs the screen.
          closeProgress();
        }

        if (documents.sharesFiles) {
          shared = await documents.shareFile(name, pack);
        } else {
          where = await documents.saveFile(name, pack);
        }
      } finally {
        closeProgress();
      }
    });
    progress.dispose();
    if (!mounted) return;
    if (skipped.isNotEmpty && (where != null || shared != null)) {
      await _showSkipped(skipped);
    }
    if (where != null) {
      _say('Project file saved: $where');
    } else if (shared == false) {
      _say('The project file was not sent anywhere.');
    }
  }

  /// A project file was made without some of its media.
  Future<void> _showSkipped(List<String> paths) {
    return showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(paths.length == 1
            ? 'One file is not in the project file'
            : '${paths.length} files are not in the project file'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('They could not be found on this device, so the '
                    'other device will show them as missing:'),
                for (final path in paths)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(path,
                        style: const TextStyle(
                            color: AppColors.textDim, fontSize: 13)),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  /// Unpacks a project file made by [_share] into a new project.
  Future<void> _openFile() async {
    PickedFile? file;
    try {
      file = await ref.read(documentServiceProvider).pickFile(const ['zip']);
    } catch (e) {
      _say('Could not open the project file. ($e)');
      return;
    }
    if (file == null) return;
    await _importBundle(file.path, file.name);
  }

  /// Unpacks the project file at [path] into a new project.
  Future<void> _importBundle(String path, String fileName) async {
    String? name;
    var dialogOpen = false;
    await _run('Could not open the project file.', () async {
      final documents = ref.read(documentServiceProvider);
      if (mounted) {
        dialogOpen = true;
        _showProgress('Opening $fileName…', null);
      }
      try {
        final project = await ref.read(projectBundlesProvider).importBundle(
              path,
              store: await _store,
              mediaDir: await documents.mediaDir(),
            );
        name = project.name;
      } finally {
        if (dialogOpen && mounted) {
          Navigator.of(context, rootNavigator: true).pop();
        }
      }
    });
    if (name != null) _say('"$name" was added to your projects.');
  }

  void _showProgress(String message, ValueListenable<double>? progress) {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      useRootNavigator: true,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(message),
              const SizedBox(height: 16),
              if (progress == null)
                const LinearProgressIndicator(minHeight: 6)
              else
                ValueListenableBuilder<double>(
                  valueListenable: progress,
                  builder: (_, value, _) => LinearProgressIndicator(
                      value: value > 0 ? value : null, minHeight: 6),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _delete(ProjectInfo info) async {
    final ok = await confirmDelete(
      context,
      title: 'Delete project?',
      message: '"${info.name}" will be deleted. Copies the app made for it '
          '(media added on a phone, freeze frames, media that came in a '
          'project file) are deleted too, unless another project uses them. '
          'Files in your own folders and in your gallery are not touched.',
    );
    if (!ok) return;
    await _run('Could not delete the project.',
        () async => (await _store).delete(info.id));
    await _cleanMedia();
  }

  @override
  Widget build(BuildContext context) {
    final projects = _projects;
    final Widget body;
    if (_error != null && projects == null) {
      body = _Message(
        icon: Icons.error_outline,
        title: 'Could not open your projects',
        detail: '$_error',
        action: FilledButton(onPressed: _reload, child: const Text('Try again')),
      );
    } else if (projects == null) {
      body = const Center(child: CircularProgressIndicator());
    } else {
      final thumbnails = ref.watch(thumbnailsProvider);
      final recent = _recent(projects);
      final damaged =
          _shown == RecentShown.photos ? const <DamagedProject>[] : _damaged;
      final empty = projects.isEmpty && _damaged.isEmpty && _folders.isEmpty;
      body = LayoutBuilder(builder: (context, box) {
        // One column on a phone, cards with a big picture on a computer.
        final narrow = box.maxWidth < 600;
        return CustomScrollView(
          key: const ValueKey('home-list'),
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              sliver: SliverToBoxAdapter(child: _header(empty)),
            ),
            if (empty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: _Message(
                  icon: Icons.movie_creation_outlined,
                  title: 'Welcome to ClipForge',
                  detail: '${_hasPhotos ? 'Your videos and photo folders' : 'Your videos'} '
                      'will be listed here. Start with one of the cards above'
                      '${ref.read(fileDropServiceProvider).supported ? ', or drop a video file on this window' : ''}.',
                  action: TourAnchor(
                    id: TourIds.openProjectFile,
                    child: TextButton.icon(
                      onPressed: _busy ? null : _openFile,
                      icon: const Icon(Icons.folder_open, size: 18),
                      label: const Text('Open project file'),
                    ),
                  ),
                ),
              )
            else ...[
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                sliver: SliverToBoxAdapter(
                  child: Row(children: [
                    _heading('Recent'),
                    const Spacer(),
                    if (_hasPhotos && _folders.isNotEmpty)
                      for (final r in RecentShown.values)
                        Padding(
                          padding: const EdgeInsets.only(left: 6),
                          child: ChoiceChip(
                            key: ValueKey('recent-${r.name}'),
                            visualDensity: VisualDensity.compact,
                            showCheckmark: false,
                            label: Text(switch (r) {
                              RecentShown.all => 'All',
                              RecentShown.videos => 'Videos',
                              RecentShown.photos => 'Photos',
                            }),
                            selected: _shown == r,
                            onSelected: (_) => _settings.setRecent(r.name),
                          ),
                        ),
                  ]),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
                sliver: SliverGrid.builder(
                  gridDelegate: narrow
                      ? const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 1,
                          mainAxisExtent: 104,
                          mainAxisSpacing: 12,
                        )
                      : const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 320,
                          mainAxisExtent: 236,
                          crossAxisSpacing: 14,
                          mainAxisSpacing: 14,
                        ),
                  itemCount: recent.length + damaged.length,
                  itemBuilder: (context, i) {
                    if (i >= recent.length) {
                      return _DamagedCard(project: damaged[i - recent.length]);
                    }
                    final info = recent[i];
                    if (info is PhotoFolder) {
                      return _FolderCard(
                        folder: info,
                        tall: !narrow,
                        onOpen: () =>
                            _showPhotos(PhotosScreen(folder: info.path)),
                      );
                    }
                    info as ProjectInfo;
                    return _ProjectCard(
                      info: info,
                      tall: !narrow,
                      thumbnails: thumbnails,
                      onOpen: () => _open(info.id),
                      onAction: (action) => switch (action) {
                        _CardAction.rename => _rename(info),
                        _CardAction.duplicate => _duplicate(info),
                        _CardAction.share => _share(info),
                        _CardAction.delete => _delete(info),
                      },
                    );
                  },
                ),
              ),
            ],
          ],
        );
      });
    }
    return FileDropZone(
      message: 'Drop to start a new video',
      enabled: !_busy,
      onDrop: _dropped,
      child: _scaffold(projects, body),
    );
  }

  Widget _heading(String text) => Text(text,
      style: Theme.of(context)
          .textTheme
          .titleSmall
          ?.copyWith(color: AppColors.textDim));

  /// Videos and photo folders ([ProjectInfo], [PhotoFolder]), what was used
  /// last first.
  List<Object> _recent(List<ProjectInfo> projects) {
    final all = <(int, Object)>[
      if (_shown != RecentShown.photos)
        for (final p in projects) (p.updatedAt.millisecondsSinceEpoch, p),
      if (_shown != RecentShown.videos)
        for (final f in _folders) (f.openedMs, f),
    ];
    mergeSort(all, compare: (a, b) => b.$1.compareTo(a.$1));
    return [for (final e in all) e.$2];
  }

  /// Above the Recent list: the areas "Photos" and "Videos", "What's new"
  /// after an update, and one tip.
  Widget _header(bool empty) {
    final version = _updatedTo;
    final advice = _advice;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (advice != null) ...[
          MoveToApplicationsLine(
            message: advice.message,
            onHow: () => showHelpArticle(context, 'move-to-applications'),
            onClose: _closeAdvice,
          ),
          const SizedBox(height: 12),
        ],
        if (version != null) ...[
          WhatsNewCard(
            version: version,
            highlights: _highlights,
            onReadAll: () {
              _closeUpdatedLine();
              openHelp(context, articleId: kWhatsNewId);
            },
            onClose: _closeUpdatedLine,
          ),
          const SizedBox(height: 12),
        ],
        if (_hasPhotos) ...[
          _heading('Photos'),
          const SizedBox(height: 8),
          StartRow(
            wrapFirst: (child) =>
                TourAnchor(id: TourIds.photosStart, child: child),
            choices: [
              StartChoice(
                id: 'photos',
                icon: Icons.photo_library_outlined,
                title: 'Open photo folder',
                detail: 'Choose the best pictures of a shoot and edit them',
                onTap: _busy ? null : _openPhotoFolder,
              ),
              if (_folders.firstOrNull case final last?)
                StartChoice(
                  id: 'photos-last',
                  icon: Icons.history,
                  title: 'Go on with "${folderName(last.path)}"',
                  detail: 'The photo folder you opened last',
                  onTap: _busy ? null : () => _showPhotos(const PhotosScreen()),
                ),
            ],
          ),
          const SizedBox(height: 16),
        ],
        _heading('Videos'),
        const SizedBox(height: 8),
        StartRow(
          wrapFirst: (child) =>
              TourAnchor(id: TourIds.newProject, child: child),
          choices: [
            StartChoice(
              id: 'new',
              icon: Icons.add_circle_outline,
              title: 'New video',
              detail: 'Put videos and photos together',
              onTap: _busy ? null : _create,
            ),
            StartChoice(
              id: 'podcast',
              icon: Icons.mic_none_outlined,
              title: 'Podcast',
              detail: 'A video and one sound file per speaker',
              onTap: _busy
                  ? null
                  : () =>
                      _create(start: EditorStart.podcast, kind: 'Podcast'),
            ),
            StartChoice(
              id: 'short',
              icon: Icons.smartphone,
              title: 'Make a short',
              detail: 'An upright piece of a video you have here',
              onTap: _busy ? null : _startShort,
            ),
          ],
        ),
        if (!ref.read(photosSupportedProvider)) ...[
          const SizedBox(height: 10),
          Text(
            'Choosing and editing photos of a shoot is only in ClipForge for '
            'Windows and Mac.',
            key: const ValueKey('photos-elsewhere'),
            style: Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(color: AppColors.textDim),
          ),
        ],
        if (_settings.tips) ...[
          const SizedBox(height: 12),
          TipLine(
            tip: tipFor(ref.read(todayProvider)()),
            onHide: () {
              _settings.setTips(false);
              _say('Tips are off. You can turn them back on in Settings.');
            },
          ),
        ],
      ],
    );
  }

  Widget _scaffold(List<ProjectInfo>? projects, Widget body) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('ClipForge',
            style: TextStyle(fontWeight: FontWeight.w700)),
        actions: [
          if (projects != null &&
              (projects.isNotEmpty || _damaged.isNotEmpty))
            TourAnchor(
              id: TourIds.openProjectFile,
              child: TextButton.icon(
                onPressed: _busy ? null : _openFile,
                icon: const Icon(Icons.folder_open, size: 20),
                label: const Text('Open project file'),
              ),
            ),
          Padding(
            padding: EdgeInsets.only(right: aboutInMenuBar ? 8 : 0),
            child: IconButton(
              tooltip: 'Help',
              icon: const Icon(Icons.help_outline, semanticLabel: 'Help'),
              onPressed: () => openHelp(context),
            ),
          ),
          // Phones have no menu bar: About and Copy version info live here.
          if (!aboutInMenuBar)
            PopupMenuButton<_HomeMore>(
              key: const ValueKey('home-more'),
              tooltip: 'More',
              icon: const Icon(Icons.more_vert, semanticLabel: 'More'),
              onSelected: (choice) => switch (choice) {
                _HomeMore.settings => openSettings(context),
                _HomeMore.whatsNew =>
                  openHelp(context, articleId: kWhatsNewId),
                _HomeMore.about => showAboutClipForge(context),
                _HomeMore.copyVersion => copyVersionInfo(context),
                _HomeMore.checkUpdates => checkForUpdatesNow(context),
                _HomeMore.feedback => openFeedback(context),
              },
              itemBuilder: (context) => [
                const PopupMenuItem(
                    key: ValueKey('home-more-settings'),
                    value: _HomeMore.settings,
                    child: Text('Settings')),
                const PopupMenuItem(
                    value: _HomeMore.whatsNew, child: Text("What's new")),
                const PopupMenuItem(
                    value: _HomeMore.checkUpdates,
                    child: Text('Check for updates')),
                const PopupMenuDivider(),
                const PopupMenuItem(
                    key: ValueKey('home-more-feedback'),
                    value: _HomeMore.feedback,
                    child: Text('Send feedback')),
                const PopupMenuItem(
                    value: _HomeMore.about, child: Text('About ClipForge')),
                const PopupMenuItem(
                    value: _HomeMore.copyVersion,
                    child: Text('Copy version info')),
              ],
            ),
        ],
      ),
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            // "Version X is available" (nothing when there is no update).
            const UpdateBanner(),
            // "What's new in 1.18.0" (once per new version) is the first
            // thing in the list itself ([_header]).
            Expanded(child: body),
          ],
        ),
      ),
      // Which build this is, small and out of the way (tap: About).
      bottomNavigationBar: const SafeArea(
        top: false,
        child: VersionLine(padding: EdgeInsets.fromLTRB(16, 4, 16, 6)),
      ),
    );
  }
}

enum _HomeMore { settings, whatsNew, about, copyVersion, checkUpdates, feedback }

class _Message extends StatelessWidget {
  const _Message({
    required this.icon,
    required this.title,
    required this.detail,
    required this.action,
  });
  final IconData icon;
  final String title;
  final String detail;
  final Widget action;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 56, color: AppColors.textDim),
            const SizedBox(height: 16),
            Text(title, style: text.titleLarge, textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Text(
              detail,
              style: text.bodyMedium?.copyWith(color: AppColors.textDim),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            action,
          ],
        ),
      ),
    );
  }
}

/// A project whose file cannot be read: shown, so that it does not just
/// vanish, but there is nothing to open.
class _DamagedCard extends StatelessWidget {
  const _DamagedCard({required this.project});
  final DamagedProject project;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final modified = project.modified;
    return Semantics(
      enabled: false,
      label: "Can't open (damaged file)",
      child: Opacity(
        opacity: 0.6,
        child: Material(
          color: AppColors.panel,
          borderRadius: BorderRadius.circular(12),
          clipBehavior: Clip.antiAlias,
          child: Row(
            children: [
              const SizedBox(
                width: 124,
                height: double.infinity,
                child: ColoredBox(
                  color: AppColors.panelHigh,
                  child: Icon(Icons.broken_image_outlined,
                      color: AppColors.textDim, size: 28),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      "Can't open (damaged file)",
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.titleMedium,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${modified == null ? '' : '${formatDate(modified)}  ·  '}'
                      'folder ${project.id}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:
                          text.bodySmall?.copyWith(color: AppColors.textDim),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 14),
            ],
          ),
        ),
      ),
    );
  }
}

enum _CardAction { rename, duplicate, share, delete }

/// "Video", or "Video from 12 photos".
String projectKind(ProjectInfo p) => p.empty
    ? 'Empty video'
    : p.videos == 0 && p.photos > 0
        ? 'Video from ${photoCount(p.photos)}'
        : 'Video';

/// What a card is, with a sign: not only by its picture.
class _Kind extends StatelessWidget {
  const _Kind(this.icon, this.text);
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Row(children: [
        Icon(icon, size: 14, color: AppColors.textDim),
        const SizedBox(width: 5),
        Expanded(
          child: Text(text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: AppColors.textDim)),
        ),
      ]);
}

/// A photo folder on the Recent list, with one of its pictures.
class _FolderCard extends StatefulWidget {
  const _FolderCard(
      {required this.folder, required this.onOpen, required this.tall});
  final PhotoFolder folder;
  final VoidCallback onOpen;
  final bool tall;

  @override
  State<_FolderCard> createState() => _FolderCardState();
}

class _FolderCardState extends State<_FolderCard> {
  String? _photo;

  @override
  void initState() {
    super.initState();
    _find();
  }

  /// Any JPEG of the folder; it is only read.
  Future<void> _find() async {
    try {
      await for (final f in Directory(widget.folder.path)
          .list(followLinks: false)
          .timeout(const Duration(seconds: 3))) {
        if (!mounted) return;
        if (f is File && photoKindOf(p.basename(f.path)) == PhotoKind.jpeg) {
          setState(() => _photo = f.path);
          return;
        }
      }
    } catch (_) {
      // Not there now, or slow: the sign stays.
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final folder = widget.folder;
    final picture = Stack(fit: StackFit.expand, children: [
      const ColoredBox(
        color: AppColors.panelHigh,
        child: Icon(Icons.photo_library_outlined,
            color: AppColors.textDim, size: 28),
      ),
      if (_photo case final path?)
        Image.file(File(path),
            fit: BoxFit.cover,
            cacheWidth: 480,
            errorBuilder: (_, _, _) => const SizedBox.shrink()),
    ]);
    final words = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(folderName(folder.path),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: text.titleMedium),
          const SizedBox(height: 4),
          _Kind(
              Icons.photo_library_outlined,
              folder.openedMs == 0
                  ? 'Photo folder'
                  : 'Photo folder · ${formatDate(DateTime.fromMillisecondsSinceEpoch(folder.openedMs))}'),
        ],
      ),
    );
    return Material(
      color: AppColors.panel,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey('recent-folder ${folder.path}'),
        onTap: widget.onOpen,
        child: Tooltip(
          message: folder.path,
          waitDuration: const Duration(milliseconds: 600),
          child: widget.tall
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: picture),
                    SizedBox(height: 60, child: words),
                  ],
                )
              : Row(children: [
                  SizedBox(
                      width: 150, height: double.infinity, child: picture),
                  Expanded(child: words),
                ]),
        ),
      ),
    );
  }
}

class _ProjectCard extends StatelessWidget {
  const _ProjectCard({
    required this.info,
    required this.thumbnails,
    required this.onOpen,
    required this.onAction,
    this.tall = false,
  });

  /// A big picture on top (computers); else a row (phones).
  final bool tall;
  final ProjectInfo info;
  final ThumbnailCache thumbnails;
  final VoidCallback onOpen;
  final ValueChanged<_CardAction> onAction;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final source = info.thumbnailSourcePath;
    final picture = Stack(
      fit: StackFit.expand,
      children: [
        const ColoredBox(
          color: AppColors.panelHigh,
          child: Icon(Icons.movie_outlined, color: AppColors.textDim, size: 28),
        ),
        if (source != null) MediaThumb(path: source, thumbnails: thumbnails),
        // The length on the picture, as video sites show it.
        Positioned(
          right: 6,
          bottom: 6,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: const Color(0xB3000000),
              borderRadius: BorderRadius.circular(4),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              child: Text(formatDuration(info.durationMs),
                  style: const TextStyle(fontSize: 11, color: Colors.white)),
            ),
          ),
        ),
      ],
    );
    final menu = PopupMenuButton<_CardAction>(
      tooltip: 'Project options',
      // Its own name, not only a tooltip: assistive tools list
      // icon-only buttons by name.
      icon: Icon(Icons.adaptive.more, semanticLabel: 'Project options'),
      onSelected: onAction,
      itemBuilder: (context) => const [
        PopupMenuItem(value: _CardAction.rename, child: Text('Rename')),
        PopupMenuItem(value: _CardAction.duplicate, child: Text('Duplicate')),
        PopupMenuItem(
            value: _CardAction.share, child: Text('Share project file')),
        PopupMenuDivider(),
        PopupMenuItem(value: _CardAction.delete, child: Text('Delete')),
      ],
    );
    final words = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          info.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: text.titleMedium,
        ),
        const SizedBox(height: 4),
        // The length is on the picture.
        _Kind(Icons.movie_outlined,
            '${projectKind(info)} · ${formatDate(info.updatedAt)}'),
      ],
    );
    if (tall) {
      return Material(
        color: AppColors.panel,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onOpen,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: picture),
              SizedBox(
                height: 60,
                child: Row(
                  children: [
                    const SizedBox(width: 14),
                    Expanded(child: words),
                    menu,
                    const SizedBox(width: 4),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Material(
      color: AppColors.panel,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpen,
        child: Row(
          children: [
            SizedBox(
              width: 150,
              height: double.infinity,
              child: picture,
            ),
            const SizedBox(width: 14),
            Expanded(child: words),
            menu,
            const SizedBox(width: 4),
          ],
        ),
      ),
    );
  }
}

/// "Photos or videos?": which tour. Null: neither.
Future<TourKind?> askTourKind(BuildContext context) => showDialog<TourKind>(
      context: context,
      builder: (context) => AlertDialog(
        key: const ValueKey('tour-kind'),
        title: const Text('Which tour would you like?'),
        content: const Text('Each takes about a minute and uses samples.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          ..._kindButtons(context),
        ],
      ),
    );

List<Widget> _kindButtons(BuildContext context) => [
      FilledButton.tonalIcon(
        key: const ValueKey('tour-photos'),
        onPressed: () => Navigator.of(context).pop(TourKind.photos),
        icon: const Icon(Icons.photo_library_outlined, size: 18),
        label: const Text('Photos'),
      ),
      FilledButton.tonalIcon(
        key: const ValueKey('tour-videos'),
        onPressed: () => Navigator.of(context).pop(TourKind.videos),
        icon: const Icon(Icons.movie_outlined, size: 18),
        label: const Text('Videos'),
      ),
    ];

/// The first-launch question: the tour to show, null for "Not now".
/// [photos]: there are two.
Future<TourKind?> showFirstLaunchOffer(BuildContext context,
    {bool photos = false}) {
  return showDialog<TourKind>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AlertDialog(
      icon: const Icon(Icons.waving_hand_outlined, size: 32),
      title: const Text('Welcome to ClipForge!'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Text(
          'Would you like a quick tour? It takes about a minute and shows '
          'you the main buttons, using a sample'
          '${photos ? '. What do you want to do first: photos or videos?' : ' project.'}\n\n'
          'You can also take it later: it is in Help (the ? at the top) any '
          'time.',
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Not now'),
        ),
        if (photos)
          ..._kindButtons(context)
        else
          FilledButton(
            onPressed: () => Navigator.of(context).pop(TourKind.videos),
            child: const Text('Show me around'),
          ),
      ],
    ),
  );
}
