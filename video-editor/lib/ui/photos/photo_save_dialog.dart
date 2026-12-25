import 'package:material_ui/material_ui.dart';

import '../../core/photos/photo_scan.dart';
import '../../media/photos/photo_engine.dart';
import '../../media/photos/photo_save.dart';
import '../publish_service.dart';
import '../theme.dart';
import 'photo_bars.dart';
import 'photo_session.dart';

/// The size chosen last time (while the app is open).
PhotoSize _lastSize = PhotoSize.social;

/// Asks for a size and a folder and saves the selected photos, with their
/// edits, as new JPEG files.
Future<void> saveAsJpeg(
    BuildContext context, PhotoSession s, PublishService system) async {
  final photos = s.targets;
  if (photos.isEmpty) return;
  if (!PhotoEngine.available) {
    return _tell(
        context,
        'Nothing to save',
        'This build of ClipForge was made without photo editing.');
  }
  final one = photos.length == 1;
  await saveNew(
      context,
      [for (final f in photos) PhotoToSave(s.fileOf(f), s.marksOf(f).edit)],
      system,
      title: one
          ? 'Save ${photos.single.title} as a new JPEG'
          : 'Save ${photoCount(photos.length)} as new JPEGs',
      originals: [for (final f in photos) ...f.files]);
}

/// Asks for a size and a folder, and saves. False: not saved.
Future<bool> saveNew(BuildContext context, List<PhotoToSave> photos,
    PublishService system,
    {required String title, required List<PhotoFile> originals}) async {
  final size = await showDialog<PhotoSize>(
      context: context, builder: (_) => _Question(title: title));
  if (size == null || !context.mounted) return false;
  _lastSize = size;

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
      builder: (_) => SavingPhotos(photos: photos, dir: dir!, size: size));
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
  const _Question({required this.title});
  final String title;
  @override
  State<_Question> createState() => _QuestionState();
}

class _QuestionState extends State<_Question> {
  PhotoSize _size = _lastSize;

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
                  for (final (size, detail) in [
                    (PhotoSize.social,
                        'At most ${PhotoSize.social.side} pixels on the long '
                            'side: for Facebook and Instagram, quick to send'),
                    (PhotoSize.full,
                        'Every pixel, best quality: for printing and keeping'),
                  ])
                    RadioListTile<PhotoSize>(
                      key: ValueKey('save-${size.name}'),
                      contentPadding: EdgeInsets.zero,
                      value: size,
                      title: Text(size.label),
                      subtitle: Text(detail),
                    ),
                ]),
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
      required this.size});
  final List<PhotoToSave> photos;
  final String dir;
  final PhotoSize size;
  @override
  State<SavingPhotos> createState() => _SavingPhotosState();
}

class _SavingPhotosState extends State<SavingPhotos> {
  int _done = 0;
  String _name = '';
  bool _stop = false;

  @override
  void initState() {
    super.initState();
    _run();
  }

  Future<void> _run() async {
    // Its memory goes back when all is saved.
    final engine = PhotoEngine();
    final result = await savePhotos(
      engine,
      widget.photos,
      widget.dir,
      widget.size,
      stop: () => _stop || !mounted,
      onProgress: (done, name) {
        if (mounted) {
          setState(() {
            _done = done;
            _name = name;
          });
        }
      },
    );
    await engine.close();
    if (mounted) Navigator.of(context).pop(result);
  }

  @override
  Widget build(BuildContext context) {
    final all = widget.photos.length;
    return PopScope(
      canPop: false,
      child: AlertDialog(
        key: const ValueKey('save-running'),
        title: Text(_stop
            ? 'Stopping…'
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
              Text(_name,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: AppColors.textDim)),
            ],
          ),
        ),
        actions: [
          TextButton(
              key: const ValueKey('save-stop'),
              onPressed: _stop ? null : () => setState(() => _stop = true),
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
