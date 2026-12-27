// "Put in a video": copies of the selected photos with their edits go into
// the folder of a video project, which then opens with them.

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/model/project.dart';
import '../../core/photos/photo_edit.dart';
import '../../core/storage/project_store.dart';
import '../../media/photos/photo_engine.dart';
import '../../media/photos/photo_save.dart';
import '../../media/photos/photo_sources.dart';
import '../format.dart';
import '../publish_service.dart';
import '../services.dart';
import '../theme.dart';
import 'photo_bars.dart';
import 'photo_save_dialog.dart';
import 'photo_session.dart';

/// The project to open, and the photos to put into it.
class PhotosForVideo {
  const PhotosForVideo(this.projectId, this.drop);
  final String projectId;
  final FileDrop drop;
}

/// "Edit in Photos": the photo of a video that is edited.
class PhotoOfVideo {
  const PhotoOfVideo(this.path, this.madeWith, this.dir);

  /// The photo itself, not the copy in the video (when it is known).
  final String path;

  /// The edits the photo in the video has now.
  final PhotoEdit madeWith;

  /// Where the copy with the new edits goes.
  final String dir;
}

/// The photo of the video with its new edits.
class EditedForVideo {
  const EditedForVideo(this.path, this.width, this.height);
  final String path;
  final int width, height;
}

/// Asks which video, and makes the copies. Null: nothing to open.
Future<PhotosForVideo?> photosToVideo(BuildContext context, PhotoSession s,
    ProjectStore store, PublishService system) async {
  final photos = await s.unchanged(s.targets);
  if (photos.isEmpty || !context.mounted || !PhotoEngine.available || store is! FileProjectStore) {
    return null;
  }
  final projects = await store.list();
  if (!context.mounted) return null;
  final to = await showDialog<_Choice>(
      context: context,
      builder: (_) => _Question(count: photos.length, projects: projects));
  if (to == null || !context.mounted) return null;

  var id = to.project;
  if (id == null) {
    final made = await store.create(await freeProjectName(
        store, 'Photos ${formatDate(DateTime.now()).split(',').first}'));
    await store.save(made.copyWith(aspect: to.shape));
    id = made.id;
  }
  if (!context.mounted) return null;
  final dir = Directory(p.join(store.rootPath, id, 'photos'));
  await dir.create(recursive: true);
  if (!context.mounted) return null;
  final result = await showDialog<SavedPhotos>(
      context: context,
      barrierDismissible: false,
      builder: (_) => SavingPhotos(
          photos: [
            for (final f in photos) PhotoToSave(s.fileOf(f), s.editsOf(f)),
          ],
          dir: dir.path,
          size: PhotoSize.video,
          idle: [s.engine]));
  final saved = result?.saved ?? const <String>[];
  if (result != null && context.mounted &&
      (result.failed.isNotEmpty || saved.isEmpty && !result.stopped)) {
    await showDialog<void>(
        context: context,
        builder: (_) =>
            SavedPhotosNote(result: result, of: photos.length, system: system));
  }
  if (saved.isEmpty || result!.stopped) {
    // Stopped, or nothing worked: as if it had not been asked.
    for (final f in saved) {
      await File(f).delete();
    }
    if (to.project == null) await store.delete(id);
    return null;
  }
  await notePhotoSources(dir.path, result);
  return PhotosForVideo(
      id, FileDrop(
          files: [for (final f in saved) DroppedFile(f)],
          globalPosition: Offset.zero));
}

class _Choice {
  const _Choice(this.project, this.shape);

  /// Null: a new one.
  final String? project;
  final CanvasAspect shape;
}

class _Question extends StatefulWidget {
  const _Question({required this.count, required this.projects});
  final int count;
  final List<ProjectInfo> projects;
  @override
  State<_Question> createState() => _QuestionState();
}

class _QuestionState extends State<_Question> {
  String? _to;
  CanvasAspect _shape = CanvasAspect.landscape16x9;

  @override
  Widget build(BuildContext context) => AlertDialog(
        key: const ValueKey('video-question'),
        title: Text('Put ${photoCount(widget.count)} in a video'),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Flexible(
                child: SingleChildScrollView(
                  child: RadioGroup<String?>(
                    groupValue: _to,
                    onChanged: (v) => setState(() => _to = v),
                    child: Column(children: [
                      const RadioListTile<String?>(
                          key: ValueKey('video-new'),
                          contentPadding: EdgeInsets.zero,
                          value: null,
                          title: Text('A new video')),
                      for (final (i, v) in widget.projects.take(30).indexed)
                        RadioListTile<String?>(
                            key: ValueKey('video-project-$i'),
                            contentPadding: EdgeInsets.zero,
                            value: v.id,
                            title: Text('At the end of "${v.name}"',
                                overflow: TextOverflow.ellipsis)),
                    ]),
                  ),
                ),
              ),
              if (_to == null) ...[
                const SizedBox(height: 8),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final (shape, name) in const [
                    (CanvasAspect.landscape16x9, 'Wide 16:9'),
                    (CanvasAspect.portrait9x16, 'Upright 9:16'),
                    (CanvasAspect.square1x1, 'Square'),
                  ])
                    ChoiceChip(
                        key: ValueKey('video-shape-${shape.name}'),
                        label: Text(name),
                        selected: _shape == shape,
                        onSelected: (_) => setState(() => _shape = shape)),
                ]),
              ],
              const SizedBox(height: 12),
              const Text(
                  'Copies with your edits go into the video, 3 seconds each. '
                  'Your originals stay as they are.',
                  style: TextStyle(color: AppColors.textDim, fontSize: 13)),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel')),
          FilledButton(
              key: const ValueKey('video-go'),
              autofocus: true,
              onPressed: () => Navigator.of(context).pop(_Choice(_to, _shape)),
              child: const Text('Put in the video')),
        ],
      );
}
