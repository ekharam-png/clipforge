import 'package:material_ui/material_ui.dart';

import '../../core/photos/photo_rejects.dart';
import '../../core/photos/photo_scan.dart';
import '../theme.dart';
import 'photo_bars.dart';
import 'photo_session.dart';

/// Asks, with the number of photos and files, and moves the files of the
/// rejected photos to the Recycle Bin after a yes.
Future<void> moveRejects(BuildContext context, PhotoSession s) async {
  final rejected = s.rejected;
  if (rejected.isEmpty) return;
  final bin = s.bin.name;
  String? why;
  for (final dir in {for (final f in rejected) f.dir}) {
    why ??= await s.bin.refusal(dir);
  }
  if (!context.mounted) return;
  if (why != null) {
    await _tell(context, 'These photos cannot go to the $bin', why, const []);
    return;
  }
  final files = await showDialog<List<PhotoFile>>(
      context: context,
      builder: (_) => _Question(rejected: rejected, bin: bin));
  if (files == null || files.isEmpty) return;
  final results = await s.recycle(files);
  if (!context.mounted) return;
  final moved = results.where((r) => r.moved).length;
  final left = [for (final r in results) if (!r.moved) r];
  if (left.isEmpty) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
          content: Text('${fileCount(moved)} moved to the $bin. '
              'You can restore ${moved == 1 ? 'it' : 'them'} from there.')));
    return;
  }
  await _tell(
      context,
      moved == 0 ? 'Nothing was moved' : '${fileCount(left.length)} not moved',
      '${moved == 0 ? '' : '${fileCount(moved)} went to the $bin. '}'
          'Still where ${left.length == 1 ? 'it was' : 'they were'}:',
      left);
}

Future<void> _tell(BuildContext context, String title, String text,
        List<RecycleResult> left) =>
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(text),
                for (final r in left.take(30))
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                        '${r.path.split(RegExp(r'[\\/]')).last}: ${r.why ?? ''}',
                        style: const TextStyle(
                            color: AppColors.textDim, fontSize: 13)),
                  ),
                if (left.length > 30) Text('and ${left.length - 30} more'),
              ],
            ),
          ),
        ),
        actions: [
          FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('OK')),
        ],
      ),
    );

String _size(List<PhotoFile> files) {
  final mb = files.fold(0, (n, f) => n + f.size) / (1024 * 1024);
  return mb >= 1024
      ? '${(mb / 1024).toStringAsFixed(1)} GB'
      : mb >= 10
          ? '${mb.round()} MB'
          : '${mb.toStringAsFixed(1)} MB';
}

class _Question extends StatefulWidget {
  const _Question({required this.rejected, required this.bin});
  final List<Photo> rejected;
  final String bin;
  @override
  State<_Question> createState() => _QuestionState();
}

class _QuestionState extends State<_Question> {
  RejectFiles _choice = RejectFiles.both;

  @override
  Widget build(BuildContext context) {
    final files = filesToRecycle(widget.rejected, _choice);
    return AlertDialog(
      key: const ValueKey('reject-question'),
      title: Text('Move rejected photos to the ${widget.bin}?'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
                'You rejected ${photoCount(widget.rejected.length)} in this '
                'folder. This counts all of them, also those the filter '
                'hides now.'),
            const SizedBox(height: 8),
            RadioGroup<RejectFiles>(
              groupValue: _choice,
              onChanged: (v) => setState(() => _choice = v!),
              child: Column(children: [
                for (final (c, name) in const [
                  (RejectFiles.both, 'Both the RAW and the JPEG files'),
                  (RejectFiles.rawOnly, 'Only the RAW files'),
                  (RejectFiles.jpegOnly, 'Only the JPEG files'),
                ])
                  () {
                    final some = filesToRecycle(widget.rejected, c);
                    return RadioListTile<RejectFiles>(
                      key: ValueKey('reject-${c.name}'),
                      contentPadding: EdgeInsets.zero,
                      value: c,
                      enabled: some.isNotEmpty,
                      title: Text(name),
                      subtitle: Text(some.isEmpty
                          ? 'There are none'
                          : '${fileCount(some.length)}, ${_size(some)}'),
                    );
                  }(),
              ]),
            ),
            const SizedBox(height: 4),
            Text('Nothing is deleted for good: you can restore the files '
                'from the ${widget.bin}.',
                style: const TextStyle(color: AppColors.textDim, fontSize: 13)),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('reject-no'),
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('No, keep them'),
        ),
        FilledButton(
          key: const ValueKey('reject-yes'),
          onPressed:
              files.isEmpty ? null : () => Navigator.of(context).pop(files),
          child: Text('Yes, move ${fileCount(files.length)}'),
        ),
      ],
    );
  }
}
