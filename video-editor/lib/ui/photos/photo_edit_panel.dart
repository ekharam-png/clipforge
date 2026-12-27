import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/photos/photo_edit.dart';
import '../../core/photos/photo_library.dart';
import '../../core/photos/photo_scan.dart';
import '../../media/photos/photo_engine.dart';
import '../app_menu.dart' show shortcutText;
import '../editor/panel_sections.dart';
import '../help/tour.dart';
import '../theme.dart';
import 'photo_bars.dart';
import 'photo_cropper.dart';
import 'photo_local.dart';
import 'photo_pane.dart' show kindName;
import 'photo_session.dart';

/// The sliders at the right of the edited photo, or the crop tools.
class PhotoEditPanel extends StatelessWidget {
  const PhotoEditPanel({
    super.key,
    required this.session,
    required this.photo,
    required this.cropping,
    required this.tool,
    required this.local,
    required this.onLocal,
    required this.onCropping,
    required this.onSave,
    required this.onSay,
  });
  final PhotoSession session;
  final Photo photo;
  final bool cropping;
  final CropTool tool;
  final LocalWork local;

  /// Opens the parts or the spots; null closes them.
  final ValueChanged<LocalPage?> onLocal;
  final ValueChanged<bool> onCropping;
  final VoidCallback onSave;

  /// Tells the user something in passing.
  final ValueChanged<String> onSay;

  @override
  Widget build(BuildContext context) {
    final s = session;
    final wrong = s.cannotEdit(s.fileOf(photo));
    final pick = photo.isPair && PhotoEngine.available
        ? _FilePick(session: s, photo: photo)
        : null;
    return ColoredBox(
      color: AppColors.panel,
      child: Material(
        type: MaterialType.transparency,
        child: wrong != null
            ? Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                  ?pick,
                  if (pick != null) const SizedBox(height: 16),
                  Text(
                    key: const ValueKey('edit-not-possible'),
                    '$wrong${pick != null ? ' Edit the ${s.fileOf(photo).kind == PhotoKind.raw ? 'JPEG' : 'RAW'} instead.' : ''}',
                    style: const TextStyle(color: AppColors.textDim)),
                ]),
              )
            : ValueListenableBuilder(
                valueListenable: s.draft,
                builder: (context, draft, _) {
                  final edit = draft ?? s.editsOf(photo);
                  return cropping
                      ? _CropTools(
                          session: s,
                          photo: photo,
                          edit: edit,
                          tool: tool,
                          onClose: () => onCropping(false),
                          onSay: onSay)
                      : local.tool.page != null
                          ? LocalPanel(
                              work: local,
                              edit: edit,
                              onClose: () => onLocal(null))
                          : _sliders(context, edit, pick);
                },
              ),
      ),
    );
  }

  Widget _sliders(BuildContext context, PhotoEdit edit, Widget? pick) {
    final s = session;
    final done = s.editsOf(photo);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
        child: pick ?? const SizedBox.shrink(),
      ),
      if (s.hasEditsLeft(photo)) EditsLeftNote(session: s, photo: photo),
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
        child: OutlinedButton.icon(
          key: const ValueKey('edit-crop'),
          onPressed: () => onCropping(true),
          icon: const Icon(Icons.crop_rotate, size: 18),
          label: const Text('Crop and straighten (R)'),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
        child: Row(children: [
          for (final (page, name, icon, n) in [
            (LocalPage.areas, 'Parts (M)', Icons.format_paint_outlined,
                edit.areas.length),
            (LocalPage.spots, 'Spots (H)', Icons.healing_outlined,
                edit.spots.length),
          ]) ...[
            if (page == LocalPage.spots) const SizedBox(width: 6),
            Expanded(
              child: Tooltip(
                message: page == LocalPage.areas
                    ? 'Edit only a part: sky, grass, snow, a person or what '
                        'you paint. Also softer skin, whiter teeth, brighter '
                        'eyes and a blurred background.'
                    : 'Remove spots and small things',
                child: OutlinedButton.icon(
                  key: ValueKey('edit-${page.name}'),
                  style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8)),
                  onPressed: () => onLocal(page),
                  icon: Badge(
                      isLabelVisible: n > 0,
                      label: Text('$n'),
                      child: Icon(icon, size: 18)),
                  label: Text(name),
                ),
              ),
            ),
          ],
        ]),
      ),
      Expanded(
        child: PanelScroll(
          key: const ValueKey('edit-sliders'),
          children: [
            _ready(context, edit),
            for (final (name, group) in kAdjustGroups)
              PanelSection(
                id: 'photo.$name',
                title: name,
                side: 14,
                changed: group.any((a) => edit.value(a) != 0),
                child: Column(children: [
                  for (final a in group)
                    AdjustSlider(
                      key: ValueKey('adjust-${a.name}'),
                      label: a.label,
                      value: edit.value(a),
                      max: a.max,
                      show: a.show,
                      colors: adjustColors(a),
                      onDrag: (v) => s.draft.value = (s.draft.value ?? done)
                          .withValue(a, v)
                          .withLook(PhotoEngine.look),
                      onDone: () => s.commitDraft(photo,
                          '${a.label} ${a.show(s.draft.value?.value(a) ?? 0)}'),
                      onSet: (v) => s.edit(
                          [photo],
                          '${a.label} ${a.show(a.tidy(v))}',
                          (e) => e.withValue(a, v)),
                    ),
                ]),
              ),
          ],
        ),
      ),
      const Divider(),
      Padding(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              for (final (key, name, tip, run) in [
                ('copy', 'Copy', 'Copy the edits of this photo (Ctrl+C)',
                    done.isNone ? null : () => copyEdits(s, onSay)),
                ('paste', 'Paste', 'Paste light and color (Ctrl+V)',
                    s.copied == null ? null : () => pasteEdits(s, onSay)),
                ('reset', 'Reset', 'Take all edits of this photo away',
                    done.isNone ? null : s.removeEdits),
              ])
                Expanded(
                  child: Tooltip(
                    message: shortcutText(tip),
                    child: TextButton(
                        key: ValueKey('edit-$key'),
                        onPressed: run,
                        child: Text(name)),
                  ),
                ),
            ]),
            TourAnchor(
              id: TourIds.photosSave,
              child: FilledButton.icon(
                key: const ValueKey('edit-save'),
                onPressed: onSave,
                icon: const Icon(Icons.save_alt, size: 18),
                label: const Text('Save as a new JPEG…'),
              ),
            ),
          ],
        ),
      ),
    ]);
  }

  /// Skin, teeth, eyes and background: one click each.
  Widget _ready(BuildContext context, PhotoEdit edit) => Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 6, 8),
        child: RecipeButtons(
          keys: 'edit-recipe',
          has: (r) => edit.areas.any((a) => a.name == r.label),
          onTap: (r) {
            onLocal(LocalPage.areas);
            if (local.tool.page == LocalPage.areas) local.startOrChoose(r);
          },
        ),
      );
}

/// What is higher than the panel can be scrolled, and the scroll bar is
/// always there to say so.
class PanelScroll extends StatefulWidget {
  const PanelScroll({super.key, required this.children, this.top = 0});
  final List<Widget> children;
  final double top;
  @override
  State<PanelScroll> createState() => _PanelScrollState();
}

class _PanelScrollState extends State<PanelScroll> {
  final _at = ScrollController();

  @override
  void dispose() {
    _at.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scrollbar(
        controller: _at,
        thumbVisibility: true,
        thickness: 6,
        child: ScrollConfiguration(
          // (this one is drawn above)
          behavior:
              ScrollConfiguration.of(context).copyWith(scrollbars: false),
          // Not a lazy list: a number that is typed must stay when it scrolls.
          child: SingleChildScrollView(
            controller: _at,
            padding: EdgeInsets.only(top: widget.top, right: 6, bottom: 8),
            child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: widget.children),
          ),
        ),
      );
}

/// Which file of a pair is edited.
class _FilePick extends StatelessWidget {
  const _FilePick({required this.session, required this.photo});
  final PhotoSession session;
  final Photo photo;

  @override
  Widget build(BuildContext context) => Tooltip(
        message: 'The RAW holds more in the dark and the bright parts; the '
            'JPEG is what the camera finished. Your edits go with the one '
            'you choose.',
        child: SegmentedButton<PhotoKind>(
          key: const ValueKey('edit-file'),
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: PhotoKind.jpeg, label: Text('Edit JPEG')),
            ButtonSegment(value: PhotoKind.raw, label: Text('Edit RAW')),
          ],
          selected: {session.fileOf(photo).kind},
          onSelectionChanged: (v) => session.mark([photo],
              'Edit the ${kindName(v.single)}', (m) => m.withEditPick(v.single)),
        ),
      );
}

/// The file that was edited is gone; the other one is not edited by itself.
class EditsLeftNote extends StatelessWidget {
  const EditsLeftNote({super.key, required this.session, required this.photo});
  final PhotoSession session;
  final Photo photo;

  @override
  Widget build(BuildContext context) {
    final here = kindName(session.fileOf(photo).kind);
    final gone = here == 'RAW' ? 'JPEG' : 'RAW';
    return Container(
      key: const ValueKey('edits-left'),
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
      decoration: BoxDecoration(
          color: AppColors.panelHigh, borderRadius: BorderRadius.circular(8)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('You edited the $gone file of this photo, and it is not in the '
            'folder any more. The $here is shown without those edits.'),
        TextButton(
          key: const ValueKey('edits-left-use'),
          onPressed: () => session.takeEditsLeft(photo),
          child: Text('Use them on the $here'),
        ),
      ]),
    );
  }
}

/// Copies the edits of the photo on the screen, and says how to go on.
Future<void> copyEdits(PhotoSession s, ValueChanged<String> say) async {
  say(await s.copyEdits()
      ? 'Edits copied. Select other photos and paste them '
          '(${shortcutText('Ctrl+V')}).'
      : 'This photo has no edits to copy.');
}

/// Gives the copied edits to the selected photos, and says to how many.
Future<void> pasteEdits(PhotoSession s, ValueChanged<String> say,
    {bool crop = false}) async {
  if (s.copied == null) return say('Copy the edits of a photo first.');
  final all = s.targets.length;
  final n = await s.pasteEdits(crop: crop);
  if (n == 0) {
    return say(all == 0
        ? 'Select the photos first.'
        : 'This build of ClipForge was made without photo editing.');
  }
  say('Edits pasted on ${photoCount(n)}.');
}

/// The colors a slider leads to.
List<Color>? adjustColors(PhotoAdjust a) => switch (a) {
      PhotoAdjust.temperature => const [
          Color(0xFF4F8DF7), Color(0xFF777B85), Color(0xFFF2C14E), //
        ],
      PhotoAdjust.tint => const [
          Color(0xFF52B95A), Color(0xFF777B85), Color(0xFFD25BC4), //
        ],
      _ => null,
    };

/// A slider with 0 in the middle, its name and its number. A drag is told
/// while it goes on ([onDrag]) and when it ends ([onDone]).
class AdjustSlider extends StatelessWidget {
  const AdjustSlider({
    super.key,
    required this.label,
    required this.value,
    required this.max,
    required this.show,
    required this.onDrag,
    required this.onDone,
    required this.onSet,
    this.colors,
    this.from,
  });
  final String label;
  final double value, max;

  /// Where it starts; null: -[max].
  final double? from;
  final String Function(double) show;
  final ValueChanged<double> onDrag;
  final VoidCallback onDone;

  /// A typed number, or 0 after a double-click on the name.
  final ValueChanged<double> onSet;
  final List<Color>? colors;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(14, 2, 8, 0),
        child: Column(children: [
          SizedBox(
            height: 24,
            child: Row(children: [
              Expanded(
                child: Tooltip(
                  message: value == 0 ? '' : 'Double-click: back to 0',
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onDoubleTap: value == 0 ? null : () => onSet(0),
                    child: Text(label, style: const TextStyle(fontSize: 13)),
                  ),
                ),
              ),
              _Number(label: label, value: value, show: show, onSet: onSet),
            ]),
          ),
          SizedBox(
            height: 24,
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 3,
                trackShape: from == null ? _FromMiddle(colors) : null,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
              ),
              child: MergeSemantics(
                child: Semantics(
                  label: label,
                  // The arrow keys stay with the photos.
                  child: ExcludeFocus(
                    child: Slider(
                      value: value.clamp(from ?? -max, max),
                      min: from ?? -max,
                      max: max,
                      semanticFormatterCallback: show,
                      onChanged: onDrag,
                      onChangeEnd: (_) => onDone(),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ]),
      );
}

/// The track is filled from 0 in the middle, not from the left.
class _FromMiddle extends SliderTrackShape with BaseSliderTrackShape {
  const _FromMiddle(this.colors);
  final List<Color>? colors;

  @override
  void paint(PaintingContext context, Offset offset,
      {required RenderBox parentBox,
      required SliderThemeData sliderTheme,
      required Animation<double> enableAnimation,
      required TextDirection textDirection,
      required Offset thumbCenter,
      Offset? secondaryOffset,
      bool isDiscrete = false,
      bool isEnabled = false,
      double additionalActiveTrackHeight = 0}) {
    final track = getPreferredRect(
        parentBox: parentBox, offset: offset, sliderTheme: sliderTheme);
    final canvas = context.canvas;
    final line = Paint()..color = AppColors.outline;
    if (colors != null) {
      line.shader = LinearGradient(colors: colors!).createShader(track);
    }
    canvas.drawRRect(
        RRect.fromRectAndRadius(track, const Radius.circular(2)), line);
    final middle = track.center;
    if (colors == null) {
      canvas.drawRect(
          Rect.fromLTRB(middle.dx, track.top, thumbCenter.dx, track.bottom),
          Paint()..color = AppColors.accent);
    }
    canvas.drawRect(Rect.fromCenter(center: middle, width: 2, height: 9),
        Paint()..color = AppColors.textDim);
  }
}

/// The number of a slider; it can be typed over.
class _Number extends StatefulWidget {
  const _Number(
      {required this.label,
      required this.value,
      required this.show,
      required this.onSet});
  final String label;
  final double value;
  final String Function(double) show;
  final ValueChanged<double> onSet;
  @override
  State<_Number> createState() => _NumberState();
}

class _NumberState extends State<_Number> {
  late final _text = TextEditingController(text: widget.show(widget.value));
  late final _focus = FocusNode()..addListener(_onFocus);

  void _onFocus() {
    if (_focus.hasFocus) {
      _text.selection =
          TextSelection(baseOffset: 0, extentOffset: _text.text.length);
    } else {
      _set();
    }
  }

  void _set() {
    final v = double.tryParse(
        _text.text.replaceAll(RegExp('[°\\s]'), '').replaceAll(',', '.'));
    if (v != null && widget.show(v) != widget.show(widget.value)) {
      widget.onSet(v);
    }
    _text.text = widget.show(widget.value);
  }

  @override
  void didUpdateWidget(_Number old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value) _text.text = widget.show(widget.value);
  }

  @override
  void dispose() {
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 54,
        child: TextField(
          controller: _text,
          focusNode: _focus,
          textAlign: TextAlign.right,
          style: TextStyle(
              fontSize: 13,
              color: widget.value == 0 ? AppColors.textDim : null),
          decoration: InputDecoration(
            isDense: true,
            contentPadding: const EdgeInsets.fromLTRB(4, 3, 6, 3),
            border: InputBorder.none,
            semanticCounterText: widget.label,
          ),
          onSubmitted: (_) => _focus.unfocus(
              disposition: UnfocusDisposition.previouslyFocusedChild),
        ),
      );
}

class _CropTools extends StatefulWidget {
  const _CropTools(
      {required this.session,
      required this.photo,
      required this.edit,
      required this.tool,
      required this.onClose,
      required this.onSay});
  final PhotoSession session;
  final Photo photo;
  final PhotoEdit edit;
  final CropTool tool;
  final VoidCallback onClose;
  final ValueChanged<String> onSay;
  @override
  State<_CropTools> createState() => _CropToolsState();
}

class _CropToolsState extends State<_CropTools> {
  PhotoFrame? _size;

  /// How the crop was when the straighten slider was taken.
  PhotoEdit? _before;
  bool _looking = false;

  @override
  void initState() {
    super.initState();
    unawaited(_read());
  }

  @override
  void didUpdateWidget(_CropTools old) {
    super.didUpdateWidget(old);
    if (old.photo.id != widget.photo.id) {
      _size = _before = null;
      unawaited(_read());
    }
  }

  Future<void> _read() async {
    final photo = widget.photo;
    final size = await widget.session.frameOf(widget.session.fileOf(photo));
    if (!mounted || photo.id != widget.photo.id || size == null) return;
    setState(() => _size = size);
    // The shape of a crop made earlier is recognised.
    final f = size.turnedBy(widget.edit.turns);
    final c = widget.edit.crop;
    final shape = c == null ? null : _known(f, f.shapeOf(c));
    if (shape != widget.tool.lock) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.tool.lock = shape;
      });
    }
  }

  static bool _same(double a, double b) => (a / b - 1).abs() < .004;

  static double? _known(PhotoFrame f, double shape) {
    for (final s in [f.shape, for (final (_, s) in kCropShapes) ...[s, 1 / s]]) {
      if (_same(s, shape)) return s;
    }
    return null;
  }

  PhotoEdit _straightened(PhotoEdit from, double to) {
    final angle = PhotoEdit.tidyAngle(to);
    final f = _size!.turnedBy(from.turns);
    return from.withFrame(
        angle: angle,
        crop: f.straightened(from.fitted(_size!).crop ?? CropBox.all,
            from.angle, angle));
  }

  Future<void> _set(String what, PhotoEdit Function(PhotoEdit) change) =>
      widget.session.edit([widget.photo], what, change);

  void _shape(double? shape, String name) {
    widget.tool.lock = shape;
    if (shape == null) return;
    unawaited(_set('Crop $name', (e) {
      final f = _size!.turnedBy(e.turns);
      final c = e.crop ?? CropBox.all;
      final most = f.largest(shape: shape);
      return e.withFrame(
          angle: e.angle,
          crop: f.shrunk(
              CropBox.centered(c.centerX, c.centerY, most.width, most.height),
              e.angle));
    }));
  }

  Future<void> _level() async {
    setState(() => _looking = true);
    double? angle;
    try {
      angle = await widget.session.engine
          .level(widget.session.fileOf(widget.photo), widget.session.editsOf(widget.photo));
    } on PhotoEngineError {
      // Said below.
    }
    if (!mounted) return;
    setState(() => _looking = false);
    if (angle == null) {
      widget.onSay('Nothing in this photo tells what is level. '
          'Use the slider.');
    } else {
      await _set('Level', (e) => _straightened(e, angle!));
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = _size;
    if (size == null) return const SizedBox.shrink();
    final s = widget.session, e = widget.edit, tool = widget.tool;
    final f = size.turnedBy(e.turns);
    final (w, h) = e.sizeOf(size);
    return ListenableBuilder(
      listenable: tool,
      builder: (context, _) {
        final lock = tool.lock;
        // Standing or lying, as the crop is now.
        final tall = w < h;
        Widget shape(String key, String name, double? r) => ChoiceChip(
              key: ValueKey('shape-$key'),
              label: Text(name),
              visualDensity: VisualDensity.compact,
              selected: r == null
                  ? lock == null
                  : lock != null && (_same(lock, r) || _same(lock, 1 / r)),
              onSelected: (_) => _shape(r, name),
            );
        return ListView(
          padding: const EdgeInsets.all(14),
          children: [
            Text('Shape', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            Wrap(spacing: 6, runSpacing: 6, children: [
              shape('free', 'Free', null),
              shape('photo', 'As the photo',
                  tall == f.shape < 1 ? f.shape : 1 / f.shape),
              for (final (name, r) in kCropShapes)
                // 3:2 is most cameras' own shape already.
                if (!_same(r, f.shape) && !_same(r, 1 / f.shape))
                  shape(
                      name,
                      tall && r != 1 ? name.split(':').reversed.join(':') : name,
                      tall ? 1 / r : r),
            ]),
            const SizedBox(height: 8),
            Row(children: [
              IconButton(
                key: const ValueKey('crop-lock'),
                tooltip: lock == null
                    ? 'Keep the shape it has now'
                    : 'Let the shape change',
                icon: Icon(lock == null ? Icons.lock_open : Icons.lock,
                    semanticLabel: lock == null
                        ? 'Keep the shape it has now'
                        : 'Let the shape change'),
                onPressed: () => tool.lock = lock == null ? w / h : null,
              ),
              Expanded(
                child: TextButton.icon(
                  key: const ValueKey('crop-swap'),
                  onPressed: () => _shape(h / w, tall ? 'landscape' : 'portrait'),
                  icon: Icon(
                      tall ? Icons.crop_landscape : Icons.crop_portrait,
                      size: 18),
                  label: Text(tall ? 'Make it landscape' : 'Make it portrait'),
                ),
              ),
            ]),
            Text(
                key: const ValueKey('crop-size'),
                '${w.round()} × ${h.round()} pixels stay',
                style: const TextStyle(color: AppColors.textDim, fontSize: 13)),
            const SizedBox(height: 16),
            Text('Straighten', style: Theme.of(context).textTheme.titleSmall),
            AdjustSlider(
              key: const ValueKey('crop-angle'),
              label: 'Angle',
              value: e.angle,
              // More can be typed.
              max: 15,
              show: (v) =>
                  '${v > 0 ? '+' : ''}${v.toStringAsFixed(v == 0 ? 0 : 1)}°',
              onDrag: (v) {
                _before ??= s.editsOf(widget.photo);
                tool.straightening = true;
                s.draft.value =
                    _straightened(_before!, v).withLook(PhotoEngine.look);
              },
              onDone: () {
                _before = null;
                tool.straightening = false;
                unawaited(s.commitDraft(widget.photo, 'Straighten'));
              },
              onSet: (v) => _set('Straighten', (e) => _straightened(e, v)),
            ),
            const SizedBox(height: 4),
            OutlinedButton(
              key: const ValueKey('crop-level'),
              onPressed: _looking ? null : _level,
              child: Text(_looking ? 'Looking…' : 'Level automatically'),
            ),
            const SizedBox(height: 16),
            Text('Turn', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 4),
            Row(children: [
              for (final right in [false, true])
                Expanded(
                  child: TextButton.icon(
                    key: ValueKey(right ? 'turn-right' : 'turn-left'),
                    onPressed: () {
                      if (lock != null) tool.lock = 1 / lock;
                      _set(right ? 'Turn right' : 'Turn left',
                          (e) => right ? e.turnedRight : e.turnedLeft);
                    },
                    icon: Icon(
                        right
                            ? Icons.rotate_90_degrees_cw_outlined
                            : Icons.rotate_90_degrees_ccw_outlined,
                        size: 18),
                    label: Text(right ? 'Right' : 'Left'),
                  ),
                ),
            ]),
            const SizedBox(height: 20),
            Row(children: [
              Expanded(
                child: TextButton(
                  key: const ValueKey('crop-reset'),
                  onPressed: e.hasFrame
                      ? () {
                          tool.lock = null;
                          _set('No crop', (e) => e.withoutFrame);
                        }
                      : null,
                  child: const Text('Reset'),
                ),
              ),
              Expanded(
                child: FilledButton(
                  key: const ValueKey('crop-done'),
                  onPressed: widget.onClose,
                  child: const Text('Done (R)'),
                ),
              ),
            ]),
          ],
        );
      },
    );
  }
}
