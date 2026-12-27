// "Inspect my video for Instagram": the window that proposes where a long
// video can be cut into parts without cutting into talking, lets each cut
// be played and moved, makes the numbered files and helps to share them.
//
// The PROJECT IS NOT CHANGED: the parts are exported ranges
// (media/parts_export.dart) and the cuts live only in this window
// (core/publish/parts.dart `PartsDraft`), so History has nothing to show.
// No network, no AI: the pauses come from the sound pictures
// (media/timeline_sound.dart).

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../core/model/project.dart' hide Clip;
import '../../core/publish/parts.dart';
import '../../media/destinations.dart';
import '../../media/export_estimate.dart';
import '../../media/export_kit.dart';
import '../../media/media_api.dart';
import '../../media/parts_export.dart';
import '../format.dart';
import '../long_jobs.dart';
import '../publish_service.dart';
import '../services.dart';
import '../theme.dart';
import 'session.dart';

/// The words of the button, the same everywhere.
const String kInspectInstagram = 'Inspect my video for Instagram';

/// What is played around a cut: this long before and after it.
const int kCutAuditionMs = 2500;

const Color _good = Color(0xFF4CD08A);
const Color _unsure = Color(0xFFFFC56B);

Color _confidenceColor(CutConfidence c) => switch (c) {
      CutConfidence.clear => _good,
      CutConfidence.weak => _unsure,
      CutConfidence.none => AppColors.danger,
    };

IconData _confidenceIcon(CutConfidence c) => switch (c) {
      CutConfidence.clear => Icons.check_circle,
      CutConfidence.weak => Icons.help,
      CutConfidence.none => Icons.warning_amber_rounded,
    };

/// Opens the window: a dialog on computers, the whole screen on phones.
Future<void> showInstagramParts(
  BuildContext context, {
  required Project project,
  required MediaEngine engine,
  required FileService files,
  required Future<TimelineSound> Function() listen,
  PublishService? publish,
  JobTracker? jobs,
  ({int fromMs, int toMs})? range,
  Map<String, String> Function(Project part)? processedSound,
  Future<Map<String, List<QuietRange>>> Function(Project part)? gates,
  void Function(int fromMs, int toMs)? onPlay,
  VoidCallback? onStopPlay,
  VoidCallback? onExportWhole,
  bool useHardwareEncoder = true,
}) {
  final phone = MediaQuery.sizeOf(context).width < 600;
  final panel = InstagramPartsPanel(
    project: project,
    engine: engine,
    files: files,
    listen: listen,
    publish: publish,
    jobs: jobs,
    range: range,
    processedSound: processedSound,
    gates: gates,
    onPlay: onPlay,
    onStopPlay: onStopPlay,
    onExportWhole: onExportWhole,
    useHardwareEncoder: useHardwareEncoder,
  );
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => phone
        ? Dialog.fullscreen(child: panel)
        : Dialog(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640, maxHeight: 760),
              child: panel,
            ),
          ),
  );
}

/// "Inspect for Instagram…" for the project open in [s]: the selected
/// part of the timeline, when there is one, limits the inspection.
Future<void> inspectForInstagram(BuildContext context, EditorSession s,
    {bool useHardwareEncoder = true}) {
  s.hooks?.stopReverse();
  s.playback.pause();
  final part = s.part.value;
  return showInstagramParts(
    context,
    project: s.project,
    engine: s.engine,
    files: s.files,
    publish: s.publish,
    jobs: s.jobs,
    range: part == null ? null : (fromMs: part.startMs, toMs: part.endMs),
    listen: s.listenToTimelineSound,
    processedSound: s.sounds.readyFiles,
    gates: s.exportGates,
    onPlay: s.playRange,
    onStopPlay: s.stopRange,
    onExportWhole: s.hooks == null ? null : () => s.hooks!.export(),
    useHardwareEncoder: useHardwareEncoder,
  );
}

enum _Step { listening, fits, choose, review, making, done, failed }

class InstagramPartsPanel extends StatefulWidget {
  const InstagramPartsPanel({
    super.key,
    required this.project,
    required this.engine,
    required this.files,
    required this.listen,
    this.publish,
    this.jobs,
    this.range,
    this.processedSound,
    this.gates,
    this.onPlay,
    this.onStopPlay,
    this.onExportWhole,
    this.useHardwareEncoder = true,
  });
  final Project project;
  final MediaEngine engine;
  final FileService files;

  /// Listens to the timeline (media/timeline_sound.dart).
  final Future<TimelineSound> Function() listen;

  /// The folder, the gallery, the share sheet, "Show in folder" and
  /// Instagram's own page. Null: the parts cannot be made.
  final PublishService? publish;
  final JobTracker? jobs;

  /// The selected part of the timeline: only that is inspected.
  final ({int fromMs, int toMs})? range;

  /// [ExportOptions.processedSound] and [ExportOptions.gates] of a part.
  final Map<String, String> Function(Project part)? processedSound;
  final Future<Map<String, List<QuietRange>>> Function(Project part)? gates;

  /// Plays the timeline from [fromMs] to [toMs] (a few seconds around a
  /// cut). Null: no Play buttons.
  final void Function(int fromMs, int toMs)? onPlay;
  final VoidCallback? onStopPlay;

  /// "Export it…" for a video that already fits in one part.
  final VoidCallback? onExportWhole;
  final bool useHardwareEncoder;

  @override
  State<InstagramPartsPanel> createState() => _InstagramPartsPanelState();
}

class _InstagramPartsPanelState extends State<InstagramPartsPanel> {
  _Step _step = _Step.listening;
  PartsInspection? _found;
  PartsKind _kind = PartsKind.oneMinute;
  PartsDraft? _draft;
  PartsShape _shape = PartsShape.keep;
  PartsSize _size = PartsSize.full;

  /// The cut being played, and the timer that ends it.
  int? _playing;
  Timer? _playTimer;

  KitRun? _run;
  bool _cancelling = false;
  double _progress = 0;
  String _now = '';
  String? _note;
  String? _error;
  String? _errorLog;

  /// What was made.
  List<String> _paths = const [];
  String? _folder;
  String? _galleryPlace;
  String? _galleryProblem;

  bool get _desktop => widget.files.canChooseSaveLocation;

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void dispose() {
    _playTimer?.cancel();
    if (_playing != null) widget.onStopPlay?.call();
    super.dispose();
  }

  Future<void> _listen() async {
    TimelineSound sound;
    try {
      sound = await widget.listen();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _step = _Step.failed;
        _error = 'The sound of this video could not be listened to.';
        _errorLog = '$e';
      });
      return;
    }
    if (!mounted) return;
    final range = widget.range;
    final found =
        inspectParts(sound, fromMs: range?.fromMs, toMs: range?.toMs);
    setState(() {
      _found = found;
      if (found.fitsInOne) {
        _step = _Step.fits;
      } else {
        _kind = found.proposals.first.kind;
        _step = _Step.choose;
      }
    });
  }

  void _toReview() {
    final found = _found!;
    final proposal = found.proposal(_kind) ?? found.proposals.first;
    _stopPlay();
    setState(() {
      _draft = PartsDraft(found.sound, proposal);
      _shape = suggestedPartsShape(widget.project, proposal.kind);
      _note = null;
      _step = _Step.review;
    });
  }

  // Playing a cut -----------------------------------------------------------

  void _stopPlay() {
    _playTimer?.cancel();
    _playTimer = null;
    if (_playing != null) {
      widget.onStopPlay?.call();
      _playing = null;
    }
  }

  void _play(int index) {
    final draft = _draft!;
    if (_playing == index) {
      setState(_stopPlay);
      return;
    }
    _stopPlay();
    final at = draft.cuts[index].ms;
    final from = (at - kCutAuditionMs).clamp(0, draft.sound.totalMs);
    final to = (at + kCutAuditionMs).clamp(0, draft.sound.totalMs);
    widget.onPlay?.call(from, to);
    setState(() => _playing = index);
    _playTimer = Timer(Duration(milliseconds: to - from + 300), () {
      if (!mounted) return;
      setState(() {
        _playing = null;
        _playTimer = null;
      });
    });
  }

  // Changing the cuts --------------------------------------------------------

  void _nudge(int index, int deltaMs) {
    _stopPlay();
    setState(() => _draft!.nudgeCut(index, deltaMs));
  }

  void _toPause(int index) {
    _stopPlay();
    final ok = _draft!.snapCutToPause(index);
    setState(() => _note = ok ? null : 'There is no pause near this cut.');
  }

  Future<void> _remove(int index) async {
    final draft = _draft!;
    _stopPlay();
    if (draft.mergeExceeds(index)) {
      final limit =
          draft.limitMs >= kLongPartLimitMs ? '3 minutes' : 'a minute';
      final yes = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Remove this cut?'),
          content: Text(
              'Parts ${index + 1} and ${index + 2} then become one part of '
              '${partLength(draft.mergedLength(index))}, which is longer '
              'than $limit. Instagram may refuse it or cut it off.'),
          actions: [
            TextButton(
              key: const ValueKey('parts-remove-keep'),
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Keep the cut'),
            ),
            FilledButton(
              key: const ValueKey('parts-remove-anyway'),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Remove the cut'),
            ),
          ],
        ),
      );
      if (yes != true || !mounted) return;
    }
    setState(() => draft.removeCut(index));
  }

  // Making the parts ---------------------------------------------------------

  Future<void> _make() async {
    final draft = _draft;
    final publish = widget.publish;
    if (draft == null || publish == null) return;
    _stopPlay();
    final project = widget.project;
    String? folder;
    try {
      folder = _desktop
          ? await publish.chooseFolder(title: 'Choose the folder for the parts')
          : await publish.appKitFolder(kitSafeName(project.name));
    } catch (e) {
      _fail('Could not prepare the place to save the parts.', '$e');
      return;
    }
    if (folder == null || !mounted) return;
    final bounds = draft.bounds;
    final names = freePartFileNames(folder, project.name, bounds.length - 1);
    final KitPlan plan;
    try {
      plan = await planParts(project, bounds,
          shape: _shape,
          size: _size,
          fileNames: names,
          useHardwareEncoder: widget.useHardwareEncoder,
          processedSound: widget.processedSound,
          gates: widget.gates);
    } on ExportException catch (e) {
      _fail(e.message, e.log);
      return;
    }
    if (!mounted) return;
    final free = await LongJobSupport.instance.freeBytes(folder);
    if (!mounted) return;
    if (free != null) {
      var need = 0;
      for (final i in plan.items) {
        need += estimateExportSize(i.project, i.options).typicalBytes;
      }
      if (!_desktop) need *= 2;
      if (free < need) {
        _fail(
            'Not enough free space: the parts need about '
            '${formatBytes(need)} and ${formatBytes(free)} is free.',
            null);
        return;
      }
    }
    String? album, albumProblem;
    final run = runExportKit(widget.engine, plan, folder,
        writeText: false,
        onFile: _desktop
            ? null
            : (file) async {
                try {
                  album = await publish.saveToAlbum(file.path, plan.folderName);
                  albumProblem = album == null
                      ? 'The app was not allowed to add the parts to the '
                          'gallery.'
                      : null;
                } catch (e) {
                  albumProblem =
                      'The parts could not be added to the gallery ($e)';
                }
              });
    setState(() {
      _step = _Step.making;
      _progress = 0;
      _cancelling = false;
      _run = run;
      _now = partLabel(0, plan.items.length);
    });
    final tracked = widget.jobs?.start(JobKind.export, cancel: () async {
      if (mounted) {
        await _cancel();
      } else {
        await run.cancel();
      }
    });
    unawaited(LongJobSupport.instance.exportStarted(
        title: 'Making the parts of ${project.name}',
        text: 'Keep ClipForge open until the parts are ready.'));
    final sub = run.progress.listen((pr) {
      if (!mounted) return;
      setState(() {
        _progress = pr.overall.clamp(0.0, 1.0);
        _now = pr.label;
      });
    });
    try {
      final result = await run.done;
      if (!mounted) return;
      setState(() {
        _step = _Step.done;
        _paths = [for (final f in result.files) f.path];
        _folder = result.folder;
        _galleryPlace = album;
        _galleryProblem = albumProblem;
      });
    } on ExportException catch (e) {
      if (!mounted) return;
      if (_cancelling || e.cancelled) {
        final made = [
          for (final n in names)
            if (File(p.join(folder, n)).existsSync()) n,
        ];
        setState(() {
          _step = _Step.review;
          _note = made.isEmpty
              ? 'Stopped. No part was made.'
              : 'Stopped. ${made.length} of ${names.length} parts were '
                  'made before that and are kept.';
        });
      } else {
        _fail(e.message, e.log);
      }
    } catch (e) {
      _fail('Making the parts stopped unexpectedly.', '$e');
    } finally {
      unawaited(LongJobSupport.instance.exportEnded());
      if (tracked != null) widget.jobs?.end(tracked);
      unawaited(sub.cancel());
      _run = null;
    }
  }

  Future<void> _cancel() async {
    final run = _run;
    if (run == null || _cancelling) return;
    setState(() => _cancelling = true);
    await run.cancel();
  }

  void _fail(String message, String? log) {
    if (!mounted) return;
    setState(() {
      _step = _Step.failed;
      _error = message;
      _errorLog = log;
    });
  }

  // Building ----------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final (body, buttons) = switch (_step) {
      _Step.listening => (_listening(text), [_closeButton()]),
      _Step.fits => _fits(text),
      _Step.choose => _choose(text),
      _Step.review => _review(text),
      _Step.making => _making(text),
      _Step.done => _doneStep(text),
      _Step.failed => _failed(text),
    };
    return PopScope(
      canPop: _step != _Step.making,
      child: SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(kInspectInstagram,
                        key: const ValueKey('parts-title'),
                        style: text.titleLarge),
                  ),
                  if (_step != _Step.making)
                    IconButton(
                      key: const ValueKey('parts-close-x'),
                      tooltip: 'Close',
                      icon: const Icon(Icons.close, semanticLabel: 'Close'),
                      onPressed: () => Navigator.maybePop(context),
                    ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                key: const ValueKey('parts-scroll'),
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                child: body,
              ),
            ),
            // The buttons stay at the bottom, under the thumb.
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                children: buttons,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _closeButton([String label = 'Close']) => TextButton(
        key: const ValueKey('parts-close'),
        onPressed: () => Navigator.maybePop(context),
        child: Text(label),
      );

  Widget _dim(String words, TextTheme text, {Key? key}) => Text(words,
      key: key, style: text.bodySmall?.copyWith(color: AppColors.textDim));

  Widget _listening(TextTheme text) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 28),
        child: Column(
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text('Listening for pauses…', style: text.bodyLarge),
            const SizedBox(height: 6),
            _dim(
                'The first time this takes a moment for a long video. '
                'Nothing leaves this device.',
                text),
          ],
        ),
      );

  (Widget, List<Widget>) _fits(TextTheme text) {
    final found = _found!;
    return (
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.check_circle, color: _good, size: 40),
          const SizedBox(height: 12),
          Text('This video already fits in one part',
              key: const ValueKey('parts-fits'), style: text.titleMedium),
          const SizedBox(height: 6),
          Text(
              '${widget.range == null ? 'It' : 'The selected part'} is '
              '${partLength(found.lengthMs)} long, under a minute: '
              'Instagram, Facebook and WhatsApp take it as it is. Export '
              'it with "Instagram post" or "WhatsApp / Telegram" as the '
              'destination.',
              style: text.bodyMedium),
        ],
      ),
      [
        _closeButton(),
        if (widget.onExportWhole != null)
          FilledButton(
            key: const ValueKey('parts-export-whole'),
            onPressed: () {
              Navigator.pop(context);
              widget.onExportWhole!();
            },
            child: const Text('Export it…'),
          ),
      ],
    );
  }

  String _lengths(List<int> lengths) =>
      lengths.length > 12
          ? '${lengths.take(10).map(partLength).join(', ')}, … '
              '(${partLength(lengths.reduce((a, b) => a < b ? a : b))} to '
              '${partLength(lengths.reduce((a, b) => a > b ? a : b))})'
          : lengths.map(partLength).join(', ');

  (Widget, List<Widget>) _choose(TextTheme text) {
    final found = _found!;
    final range = widget.range;
    return (
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
              '${range == null ? 'Your video' : 'The selected part'} is '
              '${partLength(found.lengthMs)} long. Instagram, Facebook and '
              'WhatsApp status take about a minute at a time, so it goes '
              'out in parts. ClipForge looked for pauses in the talking, so '
              'that no part starts or ends in the middle of a word.',
              style: text.bodyMedium),
          const SizedBox(height: 4),
          _dim('Your project is not changed: the parts are separate files.',
              text),
          if (range != null) ...[
            const SizedBox(height: 4),
            _dim(
                'Only the selected part of the timeline '
                '(${formatTime(found.fromMs)} to ${formatTime(found.toMs)}) '
                'is inspected. Clear the selection to inspect everything.',
                text,
                key: const ValueKey('parts-range-note')),
          ],
          if (!found.sound.heard) ...[
            const SizedBox(height: 8),
            _warning(
                'The sound could not be listened to, so the cuts are simply '
                'at equal distances. Play each one before you make the '
                'parts.',
                key: const ValueKey('parts-not-heard')),
          ],
          const SizedBox(height: 12),
          for (final (i, proposal) in found.proposals.indexed)
            _choiceCard(proposal, text, recommended: i == 0),
        ],
      ),
      [
        _closeButton(),
        FilledButton(
          key: const ValueKey('parts-next'),
          onPressed: _toReview,
          child: const Text('Check the cuts'),
        ),
      ],
    );
  }

  Widget _warning(String words, {Key? key, Color color = _unsure}) => Row(
        key: key,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, size: 16, color: color),
          const SizedBox(width: 6),
          Expanded(child: Text(words, style: const TextStyle(fontSize: 12.5))),
        ],
      );

  Widget _choiceCard(PartsProposal proposal, TextTheme text,
      {required bool recommended}) {
    final selected = _kind == proposal.kind;
    final unsure = proposal.unsureCuts;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Semantics(
        button: true,
        selected: selected,
        child: Material(
          color: selected ? AppColors.panelHigh : Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(
              color: selected ? AppColors.accent : AppColors.outline,
              width: selected ? 2 : 1,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey('parts-choice-${partsKindId(proposal.kind)}'),
            onTap: () => setState(() => _kind = proposal.kind),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    selected
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    color: selected ? AppColors.accent : AppColors.textDim,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                            '${partsKindLabel(proposal.kind)}'
                            '${recommended ? ' (recommended)' : ''}',
                            style: text.titleSmall),
                        const SizedBox(height: 2),
                        _dim(partsKindDetail(proposal.kind), text),
                        const SizedBox(height: 6),
                        Text(
                            '${proposal.count} parts: '
                            '${_lengths(proposal.lengths)}',
                            key: ValueKey(
                                'parts-lengths-${partsKindId(proposal.kind)}'),
                            style: text.bodyMedium),
                        if (unsure > 0) ...[
                          const SizedBox(height: 4),
                          Text(
                              unsure == 1
                                  ? '1 of ${proposal.cuts.length} cuts is '
                                      'not in a clear pause.'
                                  : '$unsure of ${proposal.cuts.length} cuts '
                                      'are not in a clear pause.',
                              key: ValueKey(
                                  'parts-unsure-${partsKindId(proposal.kind)}'),
                              style: text.bodySmall?.copyWith(color: _unsure)),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  (Widget, List<Widget>) _review(TextTheme text) {
    final draft = _draft!;
    final lengths = draft.lengths;
    final upright = alreadyUpright(widget.project);
    return (
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
              draft.cuts.isEmpty
                  ? 'No cuts are left: the video stays in one piece.'
                  : 'Play each cut to hear it. To move one, drag the line '
                      'on its strip or use the buttons. Bright stretches of '
                      'a strip are pauses.',
              style: text.bodyMedium),
          if (_note != null) ...[
            const SizedBox(height: 8),
            _warning(_note!, key: const ValueKey('parts-note')),
          ],
          const SizedBox(height: 10),
          for (var i = 0; i < lengths.length; i++) ...[
            _partRow(draft, i, lengths[i], text),
            if (i < draft.cuts.length) _cutCard(draft, i, text),
          ],
          const SizedBox(height: 14),
          if (!upright) ...[
            Text('Shape', style: text.labelLarge),
            const SizedBox(height: 6),
            _pick<PartsShape>(
              'parts-shape',
              const [PartsShape.keep, PartsShape.upright],
              _shape,
              (s) => s == PartsShape.keep
                  ? 'Keep the video\'s shape'
                  : 'Upright 9:16, blurred sides',
              (s) => setState(() => _shape = s),
            ),
            const SizedBox(height: 4),
            _dim(
                _shape == PartsShape.keep
                    ? 'Each part looks like the video does now.'
                    : 'For Reels and Stories: the picture stays whole, with '
                        'a blurred copy of itself filling the sides.',
                text),
            const SizedBox(height: 12),
          ],
          Text('Size', style: text.labelLarge),
          const SizedBox(height: 6),
          _pick<PartsSize>(
            'parts-size',
            const [PartsSize.full, PartsSize.small],
            _size,
            (s) => s == PartsSize.full
                ? 'Full quality (1080p)'
                : 'Small files (WhatsApp)',
            (s) => setState(() => _size = s),
          ),
          const SizedBox(height: 4),
          _dim(
              'The files are called "${partFileNames(widget.project.name, draft.count).first}" '
              'and so on. Files that are already there are never replaced.',
              text,
              key: const ValueKey('parts-names')),
        ],
      ),
      [
        TextButton(
          key: const ValueKey('parts-back'),
          onPressed: () => setState(() {
            _stopPlay();
            _step = _Step.choose;
          }),
          child: const Text('Back'),
        ),
        FilledButton(
          key: const ValueKey('parts-make'),
          onPressed: widget.publish == null ? null : _make,
          child: Text(draft.count == 1
              ? 'Make one file'
              : 'Make ${draft.count} parts'),
        ),
      ],
    );
  }

  Widget _pick<T>(String id, List<T> values, T selected,
          String Function(T) label, ValueChanged<T> onSelected) =>
      Wrap(
        spacing: 8,
        runSpacing: 6,
        children: [
          for (final v in values)
            ChoiceChip(
              key: ValueKey('$id-${(v as Enum).name}'),
              label: Text(label(v)),
              selected: v == selected,
              onSelected: (_) => onSelected(v),
            ),
        ],
      );

  Widget _partRow(PartsDraft draft, int index, int length, TextTheme text) {
    final note = draft.partNote(index);
    final over = length >= draft.limitMs;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.movie_outlined,
                  size: 18, color: AppColors.textDim),
              const SizedBox(width: 8),
              Expanded(
                child: Text(partLabel(index, draft.count),
                    style: text.titleSmall),
              ),
              Text(partLength(length),
                  key: ValueKey('part-length-$index'),
                  style: text.titleSmall?.copyWith(
                      color: over ? AppColors.danger : null,
                      fontFeatures: const [FontFeature.tabularFigures()])),
            ],
          ),
          if (note != null)
            Padding(
              padding: const EdgeInsets.only(left: 26, top: 2),
              child: Text(note,
                  key: ValueKey('part-note-$index'),
                  style: text.bodySmall
                      ?.copyWith(color: over ? AppColors.danger : _unsure)),
            ),
        ],
      ),
    );
  }

  Widget _cutCard(PartsDraft draft, int index, TextTheme text) {
    final cut = draft.cuts[index];
    final color = _confidenceColor(cut.confidence);
    Widget nudge(int ms) {
      final sign = ms < 0 ? '−' : '+';
      final amount = (ms.abs() / 1000).toStringAsFixed(1);
      final label = '$sign$amount s';
      return Tooltip(
        message: ms < 0 ? 'Cut $amount s earlier' : 'Cut $amount s later',
        child: OutlinedButton(
          key: ValueKey('cut-nudge-$index-${ms < 0 ? 'm' : 'p'}${ms.abs()}'),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(60, 48),
            padding: const EdgeInsets.symmetric(horizontal: 8),
          ),
          onPressed: () => _nudge(index, ms),
          child: Text(label),
        ),
      );
    }

    return Container(
      key: ValueKey('cut-card-$index'),
      margin: const EdgeInsets.only(left: 8, bottom: 2),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        color: AppColors.panelHigh,
        borderRadius: BorderRadius.circular(10),
        border: Border(left: BorderSide(color: color, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(_confidenceIcon(cut.confidence), size: 18, color: color),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                    'Cut ${index + 1} at ${formatTime(cut.ms)} · '
                    '${confidenceLabel(cut.confidence)}',
                    key: ValueKey('cut-line-$index'),
                    style: text.bodyMedium),
              ),
              IconButton(
                key: ValueKey('cut-remove-$index'),
                tooltip: 'Remove this cut (join the two parts)',
                icon: const Icon(Icons.delete_outline,
                    semanticLabel: 'Remove this cut'),
                onPressed: () => _remove(index),
              ),
            ],
          ),
          _dim(confidenceDetail(cut.confidence, moved: cut.moved), text),
          const SizedBox(height: 6),
          CutStrip(
            key: ValueKey('cut-strip-$index'),
            sound: draft.sound,
            cutMs: cut.ms,
            color: color,
            onDrag: (ms) {
              _stopPlay();
              setState(() => draft.moveCut(index, ms, snap: true));
            },
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (widget.onPlay != null)
                FilledButton.tonalIcon(
                  key: ValueKey('cut-play-$index'),
                  style: FilledButton.styleFrom(
                      minimumSize: const Size(88, 48)),
                  onPressed: () => _play(index),
                  icon: Icon(
                      _playing == index ? Icons.stop : Icons.play_arrow,
                      size: 20),
                  label: Text(_playing == index ? 'Stop' : 'Play'),
                ),
              nudge(-500),
              nudge(-100),
              nudge(100),
              nudge(500),
              if (cut.confidence != CutConfidence.clear)
                TextButton(
                  key: ValueKey('cut-to-pause-$index'),
                  style:
                      TextButton.styleFrom(minimumSize: const Size(64, 48)),
                  onPressed: () => _toPause(index),
                  child: const Text('Nearest pause'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  (Widget, List<Widget>) _making(TextTheme text) => (
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_cancelling ? 'Stopping…' : 'Making $_now',
                  key: const ValueKey('parts-progress-label'),
                  style: text.titleMedium),
              const SizedBox(height: 12),
              LinearProgressIndicator(value: _progress),
              const SizedBox(height: 8),
              _dim(
                  'Keep ClipForge open until the parts are ready. Parts '
                  'that are finished stay if you stop.',
                  text),
            ],
          ),
        ),
        [
          OutlinedButton(
            key: const ValueKey('parts-cancel'),
            onPressed: _cancelling ? null : _cancel,
            child: const Text('Cancel'),
          ),
        ],
      );

  (Widget, List<Widget>) _doneStep(TextTheme text) {
    final publish = widget.publish;
    final names = [for (final path in _paths) p.basename(path)];
    final instagram = destinationById('instagram')!.uploads.first;
    return (
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.check_circle, color: _good, size: 40),
          const SizedBox(height: 10),
          Text(
              names.length == 1
                  ? 'The file is ready'
                  : '${names.length} parts are ready',
              key: const ValueKey('parts-done'),
              style: text.titleMedium),
          const SizedBox(height: 4),
          if (_galleryPlace != null)
            Text('Saved to ${_galleryPlace!}', style: text.bodyMedium)
          else if (!_desktop)
            Text('Saved inside the app', style: text.bodyMedium)
          else ...[
            Text('Saved to', style: text.bodyMedium),
            SelectableText(_folder ?? '',
                style:
                    const TextStyle(color: AppColors.textDim, fontSize: 13)),
          ],
          if (_galleryProblem != null) ...[
            const SizedBox(height: 6),
            _warning(_galleryProblem!),
          ],
          const SizedBox(height: 8),
          for (final (i, n) in names.indexed)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 1),
              child: Text(n,
                  key: ValueKey('parts-file-$i'), style: text.bodySmall),
            ),
          const SizedBox(height: 4),
          _dim('Your project is as it was: nothing was cut in it.', text),
          const SizedBox(height: 14),
          if (publish != null && publish.canShare)
            PartsShareStepper(paths: _paths, publish: publish)
          else if (publish != null) ...[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  key: const ValueKey('parts-folder'),
                  onPressed: () => publish.showInFolder(_paths.first),
                  icon: const Icon(Icons.folder_open, size: 18),
                  label: const Text('Show in folder'),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('parts-open-instagram'),
                  onPressed: () => publish.openUrl(instagram.url),
                  icon: const Icon(Icons.open_in_new, size: 18),
                  label: Text('Open ${instagram.label}'),
                ),
              ],
            ),
            const SizedBox(height: 6),
            _dim(
                'ClipForge does not post anything: add the parts on '
                'Instagram or Facebook yourself, in their order. On a '
                'phone the parts can be shared straight to the apps.',
                text),
          ],
        ],
      ),
      [_closeButton('Done')],
    );
  }

  (Widget, List<Widget>) _failed(TextTheme text) => (
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.error_outline, color: AppColors.danger, size: 40),
            const SizedBox(height: 10),
            Text(_error ?? 'Something went wrong.',
                key: const ValueKey('parts-error'), style: text.bodyLarge),
            if ((_errorLog ?? '').trim().isNotEmpty) ...[
              const SizedBox(height: 8),
              SelectableText(_errorLog!.trim(),
                  maxLines: 8,
                  style:
                      const TextStyle(color: AppColors.textDim, fontSize: 12)),
            ],
          ],
        ),
        [
          _closeButton(),
          if (_draft != null)
            FilledButton(
              key: const ValueKey('parts-back-to-cuts'),
              onPressed: () => setState(() => _step = _Step.review),
              child: const Text('Back to the cuts'),
            ),
        ],
      );
}

/// A small strip of the sound around a cut (5 s each way): pauses are
/// bright bands, the line is the cut. Dragging along it moves the cut;
/// [onDrag] gets the wanted time (the panel snaps it to a pause).
class CutStrip extends StatefulWidget {
  const CutStrip({
    super.key,
    required this.sound,
    required this.cutMs,
    required this.color,
    required this.onDrag,
  });
  final TimelineSound sound;
  final int cutMs;
  final Color color;
  final ValueChanged<int> onDrag;

  /// How much time the strip shows.
  static const int spanMs = 10000;

  @override
  State<CutStrip> createState() => _CutStripState();
}

class _CutStripState extends State<CutStrip> {
  /// The time at the strip's left edge; fixed while dragging so that the
  /// sound stays still under the finger.
  int? _fromMs;
  double _dragX = 0;

  int get _from => _fromMs ?? widget.cutMs - CutStrip.spanMs ~/ 2;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final width = box.maxWidth;
      double msPerPx() => CutStrip.spanMs / (width <= 0 ? 1 : width);
      return Semantics(
        label: 'The sound around this cut. Drag to move the cut.',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: (d) {
            _fromMs = widget.cutMs - CutStrip.spanMs ~/ 2;
            _dragX = d.localPosition.dx;
          },
          onHorizontalDragUpdate: (d) {
            _dragX += d.delta.dx;
            widget.onDrag(_from + (_dragX * msPerPx()).round());
          },
          onHorizontalDragEnd: (_) => setState(() => _fromMs = null),
          onHorizontalDragCancel: () => setState(() => _fromMs = null),
          child: SizedBox(
            height: 44,
            width: double.infinity,
            child: CustomPaint(
              painter: _CutStripPainter(
                  widget.sound, _from, widget.cutMs, widget.color),
            ),
          ),
        ),
      );
    });
  }
}

class _CutStripPainter extends CustomPainter {
  _CutStripPainter(this.sound, this.fromMs, this.cutMs, this.color);
  final TimelineSound sound;
  final int fromMs;
  final int cutMs;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final r = RRect.fromRectAndRadius(
        Offset.zero & size, const Radius.circular(6));
    canvas.save();
    canvas.clipRRect(r);
    canvas.drawRect(Offset.zero & size, Paint()..color = AppColors.background);
    double x(int ms) => (ms - fromMs) / CutStrip.spanMs * size.width;
    // Outside the video.
    final outside = Paint()..color = const Color(0xFF000000);
    if (fromMs < 0) canvas.drawRect(Rect.fromLTRB(0, 0, x(0), size.height), outside);
    if (fromMs + CutStrip.spanMs > sound.totalMs) {
      canvas.drawRect(
          Rect.fromLTRB(x(sound.totalMs), 0, size.width, size.height), outside);
    }
    // The pauses.
    for (final pause in sound.pauses) {
      if (pause.endMs < fromMs) continue;
      if (pause.startMs > fromMs + CutStrip.spanMs) break;
      canvas.drawRect(
          Rect.fromLTRB(x(pause.startMs), 0, x(pause.endMs), size.height),
          Paint()
            ..color = (pause.clear ? _good : _unsure).withValues(alpha: 0.28));
    }
    // The talk: bars from the level curve (-30 .. +20 dB around the line
    // that counts as talking).
    final levels = sound.levels;
    if (levels != null) {
      final bar = Paint()..color = AppColors.textDim;
      for (var px = 0.0; px < size.width; px += 3) {
        final ms = fromMs + (px / size.width * CutStrip.spanMs).round();
        final i = ms ~/ sound.hopMs;
        if (ms < 0 || i < 0 || i >= levels.length) continue;
        final h = ((levels[i] + 300) / 500).clamp(0.04, 1.0) * (size.height - 8);
        canvas.drawRect(
            Rect.fromLTWH(px, (size.height - h) / 2, 2, h), bar);
      }
    }
    // The cut.
    final cx = x(cutMs);
    canvas.drawRect(Rect.fromLTWH(cx - 1.5, 0, 3, size.height),
        Paint()..color = color);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CutStripPainter old) =>
      old.fromMs != fromMs ||
      old.cutMs != cutMs ||
      old.color != color ||
      !identical(old.sound, sound);
}

/// Sharing the parts from a phone: all at once (WhatsApp takes several),
/// or one at a time for Instagram and Facebook, which take one video per
/// share - "Next part" shares the part shown and moves on; "Back" goes to
/// the one before.
class PartsShareStepper extends StatefulWidget {
  const PartsShareStepper({
    super.key,
    required this.paths,
    required this.publish,
  });

  /// The parts, in order.
  final List<String> paths;
  final PublishService publish;

  @override
  State<PartsShareStepper> createState() => _PartsShareStepperState();
}

class _PartsShareStepperState extends State<PartsShareStepper> {
  /// The part "Next part" shares (0-based); the count when all are done.
  int _next = 0;
  bool _busy = false;
  String? _problem;

  int get _count => widget.paths.length;

  Future<void> _share(List<String> paths, {bool step = false}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      await widget.publish.share(paths);
      if (step && mounted) setState(() => _next++);
    } catch (e) {
      if (mounted) {
        setState(() => _problem = 'The share sheet could not be opened ($e)');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final dim = text.bodySmall?.copyWith(color: AppColors.textDim);
    if (_count == 1) {
      return FilledButton.icon(
        key: const ValueKey('share-all'),
        onPressed: _busy ? null : () => _share(widget.paths),
        icon: const Icon(Icons.share, size: 18),
        label: const Text('Share'),
      );
    }
    final allDone = _next >= _count;
    return Column(
      key: const ValueKey('parts-share'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('One at a time', style: text.titleSmall),
        const SizedBox(height: 2),
        Text(
            'Instagram and Facebook take one video per share. Share a '
            'part, post it, come back here for the next.',
            style: dim),
        const SizedBox(height: 8),
        Text(
            allDone
                ? 'All $_count parts were shared'
                : 'Next: ${partLabel(_next, _count)}',
            key: const ValueKey('share-next-label'),
            style: text.titleMedium),
        if (!allDone)
          Text(p.basename(widget.paths[_next]),
              key: const ValueKey('share-next-file'), style: dim),
        const SizedBox(height: 8),
        Row(
          children: [
            OutlinedButton(
              key: const ValueKey('share-back'),
              style:
                  OutlinedButton.styleFrom(minimumSize: const Size(72, 48)),
              onPressed:
                  _busy || _next == 0 ? null : () => setState(() => _next--),
              child: const Text('Back'),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: allDone
                  ? OutlinedButton(
                      key: const ValueKey('share-again'),
                      style: OutlinedButton.styleFrom(
                          minimumSize: const Size(72, 48)),
                      onPressed: () => setState(() => _next = 0),
                      child: const Text('Start again'),
                    )
                  : FilledButton.icon(
                      key: const ValueKey('share-next'),
                      style: FilledButton.styleFrom(
                          minimumSize: const Size(72, 48)),
                      onPressed: _busy
                          ? null
                          : () => _share([widget.paths[_next]], step: true),
                      icon: const Icon(Icons.share, size: 18),
                      label: Text(_next == 0
                          ? 'Share part 1'
                          : 'Next part (${_next + 1} of $_count)'),
                    ),
            ),
          ],
        ),
        const Divider(height: 28),
        Text('All at once', style: text.titleSmall),
        const SizedBox(height: 2),
        Text(
            'Good for WhatsApp, which takes several videos in one go. '
            'Sharing all parts to Instagram Stories at once has not been '
            'tried, and Instagram\'s share may not take them: use "One at '
            'a time" for Instagram and Facebook.',
            key: const ValueKey('share-all-note'),
            style: dim),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const ValueKey('share-all'),
          style: OutlinedButton.styleFrom(minimumSize: const Size(72, 48)),
          onPressed: _busy ? null : () => _share(widget.paths),
          icon: const Icon(Icons.share, size: 18),
          label: Text('Share all $_count parts'),
        ),
        if (_problem != null) ...[
          const SizedBox(height: 8),
          Text(_problem!, style: const TextStyle(fontSize: 13)),
        ],
      ],
    );
  }
}
