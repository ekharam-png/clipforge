// The parts of "Inspect my video for Instagram" as files: numbered
// exports of RANGES of the project ("Ski day, part 1 of 4.mp4"). The
// project itself is not changed - each part is the project of its range
// in memory ([partProject], the way a short is cut out), and the files
// are made one after another by the runner of "Export several…"
// ([runExportKit]: overall progress, Cancel, half files never under a
// real name). Size and bitrate come from the destinations table (the
// Instagram / Shorts rows: 1080p, full quality; the WhatsApp row: a small
// file). Pure Dart.

import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/model/project.dart';
import '../core/publish/parts.dart';
import 'destinations.dart';
import 'export_kit.dart';
import 'media_api.dart';

/// The shape of the parts.
enum PartsShape {
  /// The video's own shape.
  keep,

  /// Upright 9:16; a video of another shape gets blurred sides (as a
  /// short does).
  upright,
}

/// How big the files are.
enum PartsSize {
  /// 1080p, full quality: Instagram, Facebook.
  full,

  /// A small file (720p) that is quick to send: WhatsApp.
  small,
}

String partsShapeId(PartsShape s) => s == PartsShape.keep ? 'keep' : 'upright';
String partsSizeId(PartsSize s) => s == PartsSize.full ? 'full' : 'small';

const CanvasAspect _upright = CanvasAspect.portrait9x16;

/// True when [project] is upright 9:16 already (the shape question is not
/// asked then).
bool alreadyUpright(Project project) => !shapeDiffers(project, _upright);

/// The shape to suggest: the video's own, except for "Longer parts"
/// (Reels are upright).
PartsShape suggestedPartsShape(Project project, PartsKind kind) =>
    kind == PartsKind.longer && !alreadyUpright(project)
        ? PartsShape.upright
        : PartsShape.keep;

/// The row of the destinations table the parts take their size and
/// quality from.
KitChoice partsChoice(PartsShape shape, PartsSize size) => KitChoice(
    destinationById(size == PartsSize.small
        ? 'whatsapp'
        : (shape == PartsShape.upright ? 'shorts' : 'instagram'))!);

/// [project] in the shape and size of the parts (in memory).
Project partsVariant(Project project, PartsShape shape, PartsSize size) {
  if (shape == PartsShape.upright && !alreadyUpright(project)) {
    return destinationVariant(project, KitChoice(destinationById('shorts')!));
  }
  if (size == PartsSize.small) return project;
  return destinationVariant(project, KitChoice(destinationById('instagram')!),
      keepShape: true);
}

/// "Ski day, part 1 of 4.mp4" … for [count] parts. No name that [exists]
/// is given: the whole set then becomes "Ski day (2), part 1 of 4.mp4"
/// and so on, so an earlier set is never overwritten or mixed with.
List<String> partFileNames(String projectName, int count,
    {bool Function(String name)? exists}) {
  final base = kitSafeName(projectName);
  List<String> names(String b) => [
        for (var i = 1; i <= count; i++)
          count == 1 ? '$b.mp4' : '$b, part $i of $count.mp4',
      ];
  if (exists == null) return names(base);
  for (var n = 1; n < 1000; n++) {
    final set = names(n == 1 ? base : '$base ($n)');
    if (!set.any(exists)) return set;
  }
  return names('$base (${DateTime.now().millisecondsSinceEpoch})');
}

/// [partFileNames] that are free in [folder].
List<String> freePartFileNames(String folder, String projectName, int count) =>
    partFileNames(projectName, count, exists: (name) {
      try {
        return FileSystemEntity.typeSync(p.join(folder, name)) !=
                FileSystemEntityType.notFound ||
            File(p.join(
                    folder,
                    '${p.basenameWithoutExtension(name)}.part'
                    '${p.extension(name)}'))
                .existsSync();
      } on FileSystemException {
        return false;
      }
    });

/// "Part 2 of 4".
String partLabel(int index, int count) =>
    count == 1 ? 'The whole video' : 'Part ${index + 1} of $count';

/// The plan of the parts between [bounds] (start, the cuts, end; timeline
/// times of [project]) as one job for [runExportKit]: file [n] is called
/// [fileNames] `[n]`. [processedSound] and [gates] are asked per part
/// (a cut makes new pieces with their own ids). Throws [ExportException]
/// when a part holds no video.
Future<KitPlan> planParts(
  Project project,
  List<int> bounds, {
  PartsShape shape = PartsShape.keep,
  PartsSize size = PartsSize.full,
  required List<String> fileNames,
  int fps = 30,
  bool useHardwareEncoder = true,
  Map<String, String> Function(Project part)? processedSound,
  Future<Map<String, List<QuietRange>>> Function(Project part)? gates,
}) async {
  final count = bounds.length - 1;
  if (count < 1 || fileNames.length != count) {
    throw ExportException('The parts cannot be made: ${fileNames.length} '
        'names for $count parts.');
  }
  final variant = partsVariant(project, shape, size);
  final choice = partsChoice(shape, size);
  final items = <KitItem>[];
  for (var i = 0; i < count; i++) {
    final part = partProject(variant, bounds[i], bounds[i + 1]);
    if (part == null) {
      throw ExportException('${partLabel(i, count)} holds no video.');
    }
    items.add(KitItem(
      choice: choice,
      project: part,
      options: destinationOptions(choice,
          fps: fps,
          useHardwareEncoder: useHardwareEncoder,
          processedSound: processedSound?.call(part) ?? const {},
          gates: gates == null ? const {} : await gates(part)),
      fileName: fileNames[i],
      name: partLabel(i, count),
      reshaped: variant.aspect != project.aspect,
    ));
  }
  return KitPlan(project, items);
}
