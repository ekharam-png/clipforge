import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/photos/photo_scan.dart';
import '../../media/photos/photo_engine.dart';
import '../../media/photos/photo_save.dart';
import '../app_settings.dart';
import '../publish_service.dart';
import '../theme.dart';
import 'photo_bars.dart';
import 'photo_mark.dart';
import 'photo_session.dart';

/// The sizes that are offered when copies are saved, and what each is for.
const kSaveSizes = [
  (PhotoSize.social,
      'At most 2048 pixels on the long side: for Facebook and Instagram, '
          'quick to send'),
  (PhotoSize.full, 'Every pixel, best quality: for printing and keeping'),
];

/// The size that was chosen last ([AppSettings.photoSize]).
PhotoSize savedPhotoSize(AppSettings settings) =>
    settings.photoSize == PhotoSize.full.name
        ? PhotoSize.full
        : PhotoSize.social;

/// Asks for a size and a folder and saves the selected photos, with their
/// edits, as new JPEG files.
Future<void> saveAsJpeg(
    BuildContext context, PhotoSession s, PublishService system) async {
  if (!s.targets.any(s.canSave)) return;
  final photos = await s.unchanged(s.targets);
  if (photos.isEmpty || !context.mounted) return;
  if (!PhotoEngine.available) {
    return _tell(
        context,
        'Nothing to save',
        'This build of ClipForge was made without photo editing.');
  }
  final one = photos.length == 1;
  await saveNew(
      context,
      [for (final f in photos) PhotoToSave(s.fileOf(f), s.editsOf(f))],
      system,
      idle: [s.engine],
      title: one
          ? 'Save ${photos.single.title} as a new JPEG'
          : 'Save ${photoCount(photos.length)} as new JPEGs',
      originals: [for (final f in photos) ...f.files]);
}

/// Asks for a size and a folder, and saves. False: not saved.
Future<bool> saveNew(BuildContext context, List<PhotoToSave> photos,
    PublishService system,
    {required String title,
    required List<PhotoFile> originals,
    required List<PhotoEngine> idle}) async {
  final settings =
      ProviderScope.containerOf(context).read(appSettingsProvider);
  final size = await showDialog<PhotoSize>(
      context: context,
      builder: (_) => _Question(title: title, settings: settings));
  if (size == null || !context.mounted) return false;
  unawaited(settings.setPhotoSize(size.name));
  final mark =
      settings.photoMarkOn ? await drawPhotoMark(settings.photoMark) : null;
  if (!context.mounted) return false;

  String? dir;
  while (dir == null) {
    dir = await system.chooseFolder(
        title: 'Where should the new JPEG files go?');
    if (dir == null || !context.mounted) return false;
    if (isAmongOriginals(dir, originals)) {
      final here = await showDialog<bool>(
          context: context, builder: (_) => const _AmongOriginals());
      if (here == null || !context.mounted) return false;
      if (!here) dir = null;
    }
  }
  final result = await showDialog<SavedPhotos>(
      context: context,
      barrierDismissible: false,
      builder: (_) => SavingPhotos(
          photos: photos, dir: dir!, size: size, mark: mark, idle: idle));
  if (result == null || !context.mounted) return false;
  await showDialog<void>(
      context: context,
      builder: (_) => SavedPhotosNote(result: result, of: photos.length, system: system));
  return result.saved.isNotEmpty;
}

Future<void> _tell(BuildContext context, String title, String text) =>
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Text(text)),
        actions: [
          FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('OK')),
        ],
      ),
    );

class _Question extends StatefulWidget {
  const _Question({required this.title, required this.settings});
  final String title;
  final AppSettings settings;
  @override
  State<_Question> createState() => _QuestionState();
}

class _QuestionState extends State<_Question> {
  late PhotoSize _size = savedPhotoSize(widget.settings);

  @override
  Widget build(BuildContext context) => AlertDialog(
        key: const ValueKey('save-question'),
        title: Text(widget.title),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              RadioGroup<PhotoSize>(
                groupValue: _size,
                onChanged: (v) => setState(() => _size = v!),
                child: Column(children: [
                  for (final (size, detail) in kSaveSizes)
                    RadioListTile<PhotoSize>(
                      key: ValueKey('save-${size.name}'),
                      contentPadding: EdgeInsets.zero,
                      value: size,
                      title: Text(size.label),
                      subtitle: Text(detail),
                    ),
                ]),
              ),
              if (widget.settings.photoMark.trim().isNotEmpty)
                CheckboxListTile(
                  key: const ValueKey('save-mark'),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: widget.settings.photoMarkOn,
                  onChanged: (v) => setState(
                      () => widget.settings.setPhotoMarkOn(v ?? false)),
                  title: Text('Write "${widget.settings.photoMark.trim()}" '
                      'in the corner'),
                ),
              const SizedBox(height: 8),
              Text(
                  'Your originals stay as they are. The new files also keep '
                  'the date and the camera, but not the place.',
                  style:
                      const TextStyle(color: AppColors.textDim, fontSize: 13)),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel')),
          FilledButton(
              key: const ValueKey('save-choose'),
              autofocus: true,
              onPressed: () => Navigator.of(context).pop(_size),
              child: const Text('Choose a folder…')),
        ],
      );
}

class _AmongOriginals extends StatelessWidget {
  const _AmongOriginals();
  @override
  Widget build(BuildContext context) => AlertDialog(
        key: const ValueKey('save-among'),
        title: const Text('Save among your originals?'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: const Text('This folder belongs to the shoot itself. The new '
              'files get names of their own and no original changes, but '
              'they would then show up between your photos.'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel')),
          TextButton(
              key: const ValueKey('save-among-yes'),
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Save here')),
          FilledButton(
              key: const ValueKey('save-among-no'),
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Choose another folder')),
        ],
      );
}

class SavingPhotos extends StatefulWidget {
  const SavingPhotos(
      {super.key,
      required this.photos,
      required this.dir,
      required this.size,
      this.mark,
      required this.idle});
  final List<PhotoToSave> photos;

  /// They have nothing to draw while this is open, so that saving gets
  /// their memory: a large photo needs all there is.
  final List<PhotoEngine> idle;
  final String dir;
  final PhotoSize size;
  final PhotoMark? mark;
  @override
  State<SavingPhotos> createState() => SavingPhotosState();
}

class SavingPhotosState extends State<SavingPhotos> {
  /// The one that is saving now.
  static SavingPhotosState? _running;

  /// The app wants to close. True when nothing is being saved, or the user
  /// says to stop it.
  static Future<bool> mayClose() => _running?._askToClose() ?? Future.value(true);

  /// Gone when an engine that was stopped in the middle of a photo has
  /// given its memory back. (What it is doing cannot be interrupted, only
  /// not waited for.) Two at once could need more than there is.
  static Future<void>? _ending;

  int _done = 0;
  String _name = '';
  bool _stop = false, _waiting = false, _slow = false;
  Timer? _patience;

  /// Set while the user is asked whether the app may close.
  Completer<bool>? _close;

  // Its memory goes back when all is saved.
  final PhotoEngine _engine = PhotoEngine();

  @override
  void initState() {
    super.initState();
    _running = this;
    for (final e in widget.idle) {
      unawaited(e.rest());
    }
    _run();
  }

  @override
  void dispose() {
    _patience?.cancel();
    if (identical(_running, this)) _running = null;
    super.dispose();
  }

  Future<bool> _askToClose() {
    if (_close == null) setState(() => _close = Completer());
    return _close!.future;
  }

  void _answer(bool close) {
    final asked = _close;
    if (close) _stopNow();
    if (mounted) setState(() => _close = null);
    asked?.complete(close);
  }

  /// Does not wait for the photo that is being made: nothing of it is
  /// written.
  void _stopNow() {
    if (_stop) return;
    setState(() => _stop = true);
    final end = Future.wait([?_ending, _engine.close()]);
    _ending = end;
    unawaited(end.whenComplete(() {
      if (identical(_ending, end)) _ending = null;
    }));
    if (_waiting) _leave(SavedPhotos()..stopped = true);
  }

  void _leave(SavedPhotos result) {
    if (!mounted) return;
    // It was finished while the user was still thinking.
    if (_close != null) _answer(false);
    Navigator.of(context).pop(result);
  }

  Future<void> _run() async {
    if (_ending case final before?) {
      _waiting = true;
      await before;
      if (_stop || !mounted) return;
      setState(() => _waiting = false);
    }
    final result = await savePhotos(
      _engine,
      widget.photos,
      widget.dir,
      widget.size,
      mark: widget.mark,
      stop: () => _stop || !mounted,
      onProgress: (done, name) {
        if (mounted) {
          setState(() {
            _done = done;
            _name = name;
            _slow = false;
          });
          _patience?.cancel();
          _patience = Timer(const Duration(seconds: 15), () {
            if (mounted) setState(() => _slow = true);
          });
        }
      },
    );
    if (!_stop) await _engine.close();
    _leave(result);
  }

  @override
  Widget build(BuildContext context) {
    final all = widget.photos.length;
    return PopScope(
      canPop: false,
      child: AlertDialog(
        key: const ValueKey('save-running'),
        title: Text(_close != null
            ? 'Close ClipForge while it is saving?'
            : all == 1
                ? 'Saving…'
                : 'Saving photo ${_done + 1} of $all'),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LinearProgressIndicator(value: all == 1 ? null : _done / all),
              const SizedBox(height: 10),
              Text(_waiting ? 'The save you stopped is still ending…' : _name,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: AppColors.textDim)),
              if (_close != null) ...[
                const SizedBox(height: 10),
                Text(all == 1
                    ? 'The new photo is not saved yet.'
                    : '$_done of $all photos are saved. The others will not be.'),
              ] else if (_slow) ...[
                const SizedBox(height: 10),
                const Text(
                    key: ValueKey('save-slow'),
                    'A large photo can take some minutes on a slow computer.'),
              ],
            ],
          ),
        ),
        actions: _close != null
            ? [
                TextButton(
                    key: const ValueKey('save-close-yes'),
                    onPressed: () => _answer(true),
                    child: const Text('Stop and close')),
                FilledButton(
                    key: const ValueKey('save-close-no'),
                    autofocus: true,
                    onPressed: () => _answer(false),
                    child: const Text('Keep saving')),
              ]
            : [
                TextButton(
                    key: const ValueKey('save-stop'),
                    onPressed: _stop ? null : _stopNow,
                    child: const Text('Stop')),
              ],
      ),
    );
  }
}

class SavedPhotosNote extends StatelessWidget {
  const SavedPhotosNote(
      {super.key, required this.result, required this.of, required this.system});
  final SavedPhotos result;
  final int of;
  final PublishService system;

  @override
  Widget build(BuildContext context) {
    final saved = result.saved, failed = result.failed;
    return AlertDialog(
      key: const ValueKey('save-result'),
      title: Text(saved.length == of
          ? '${photoCount(of)} saved'
          : '${saved.length} of ${photoCount(of)} saved'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (result.stopped) const Text('You stopped it.'),
              if (saved.length == 1)
                Text(saved.single.split(RegExp(r'[\\/]')).last),
              for (final (name, why) in failed.take(30))
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text('$name: $why',
                      style: const TextStyle(
                          color: AppColors.textDim, fontSize: 13)),
                ),
              if (failed.length > 30) Text('and ${failed.length - 30} more'),
            ],
          ),
        ),
      ),
      actions: [
        if (saved.isNotEmpty)
          TextButton(
              key: const ValueKey('save-show'),
              onPressed: () => system.showInFolder(saved.first),
              child: const Text('Show in the folder')),
        FilledButton(
            key: const ValueKey('save-ok'),
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('OK')),
      ],
    );
  }
}
