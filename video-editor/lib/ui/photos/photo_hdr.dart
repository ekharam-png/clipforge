// "HDR": several photos of one scene, darker and brighter ones, become one
// new photo that shows both the dark and the bright parts.

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/photos/photo_edit.dart';
import '../../core/photos/photo_library.dart';
import '../../core/photos/photo_scan.dart';
import '../../media/photos/photo_engine.dart';
import '../../media/photos/photo_hdr.dart';
import '../publish_service.dart';
import '../theme.dart';
import 'photo_bars.dart';
import 'photo_drawing.dart';
import 'photo_edit_panel.dart';
import 'photo_save_dialog.dart';
import 'photo_session.dart';

/// Puts the selected photos together.
Future<void> makeHdr(BuildContext context, PhotoSession s,
    PublishService system, ValueChanged<String> say) async {
  final photos = await s.unchanged(s.targets);
  if (!context.mounted) return;
  if (photos.length < 2 || !PhotoEngine.available) return;
  if (photos.length > PhotoEngine.mostTogether) {
    return say('HDR takes 2 to ${PhotoEngine.mostTogether} photos of the same scene.');
  }
  await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _Hdr(photos: photos, system: system, page: s.engine));
}

class _Hdr extends StatefulWidget {
  const _Hdr(
      {required this.photos, required this.system, required this.page});
  final PhotoEngine page;
  final List<Photo> photos;
  final PublishService system;
  @override
  State<_Hdr> createState() => _HdrState();
}

class _HdrState extends State<_Hdr> {
  static const _sliders = [
    PhotoAdjust.exposure, PhotoAdjust.shadows, PhotoAdjust.highlights, //
    PhotoAdjust.contrast, PhotoAdjust.saturation, PhotoAdjust.clarity,
  ];

  final PhotoEngine _engine = PhotoEngine();
  late final PhotoDrawing _drawing = PhotoDrawing(_engine)..addListener(_drawn);

  /// The RAW files hold more; the JPEGs when there is not one for every
  /// photo, or they cannot be read.
  late bool _raw = allHave(widget.photos, PhotoKind.raw);
  PhotoEdit _edit = hdrStart();
  late PhotoFile _photo = _together();
  bool _live = false;
  String? _problem;
  int? _side;

  PhotoFile _together() => hdrOf(widget.photos, _edit, raw: _raw).file;

  void _drawn() {
    if (!mounted) return;
    setState(() {
      _problem = _drawing.problem;
      if (_problem != null && _raw && allHave(widget.photos, PhotoKind.jpeg)) {
        _raw = false;
        _photo = _together();
        _problem = null;
      }
    });
  }

  @override
  void dispose() {
    _drawing.dispose();
    _engine.close();
    super.dispose();
  }

  void _set(PhotoEdit edit, {bool live = false}) => setState(() {
        _edit = edit;
        _live = live;
      });

  Future<void> _save() async {
    final saved = await saveNew(
        context,
        [hdrOf(widget.photos, _edit, raw: _raw)],
        widget.system,
        idle: [_engine, widget.page],
        title: 'Save the HDR photo',
        originals: [for (final f in widget.photos) ...f.files]);
    if (saved && mounted) Navigator.of(context).pop();
  }

  Widget _picture() => LayoutBuilder(builder: (context, box) {
        // Another size later would mean putting them together again.
        final side = _side ??= (box.biggest.longestSide * MediaQuery.devicePixelRatioOf(context))
            .ceil().clamp(64, 2400);
        // (not while the page is built)
        SchedulerBinding.instance.addPostFrameCallback((_) {
          if (mounted) _drawing.want(DrawingWish(_photo, _edit, side, live: _live));
        });
        final image = _drawing.picture?.image;
        if (_problem case final why?) {
          return Center(
              child: Text(why, key: const ValueKey('hdr-problem'), textAlign: TextAlign.center));
        }
        if (image == null) {
          return Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 14),
              Text('Putting ${photoCount(widget.photos.length)} together…'),
            ]),
          );
        }
        return RawImage(
            key: const ValueKey('hdr-picture'), image: image, fit: BoxFit.contain);
      });

  @override
  Widget build(BuildContext context) {
    final ready = _drawing.picture != null && _problem == null;
    return Dialog(
      key: const ValueKey('hdr'),
      insetPadding: const EdgeInsets.all(28),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
        child: Row(children: [
          Expanded(child: _picture()),
          const SizedBox(width: 12),
          SizedBox(
            width: 270,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Expanded(
                child: ListView(children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 0, 8, 10),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('HDR from ${photoCount(widget.photos.length)}',
                          style: Theme.of(context).textTheme.titleLarge),
                      const SizedBox(height: 6),
                      Text(
                          'From the ${_raw ? 'RAW files' : 'JPEGs'}, without '
                          'their edits. Every part comes from the photos that '
                          'show it best. Your originals stay as they are.',
                          style: const TextStyle(color: AppColors.textDim, fontSize: 13)),
                    ]),
                  ),
                  if (ready)
                    for (final a in _sliders)
                      AdjustSlider(
                        key: ValueKey('hdr-${a.name}'),
                        label: a.label,
                        value: _edit.value(a),
                        max: a.max,
                        show: a.show,
                        colors: adjustColors(a),
                        onDrag: (v) => _set(_edit.withValue(a, v), live: true),
                        onDone: () => _set(_edit),
                        onSet: (v) => _set(_edit.withValue(a, v)),
                      ),
                ]),
              ),
              Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                TextButton(
                    key: const ValueKey('hdr-cancel'),
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Cancel')),
                const SizedBox(width: 8),
                FilledButton(
                    key: const ValueKey('hdr-save'),
                    onPressed: ready ? _save : null,
                    child: const Text('Save…')),
              ]),
            ]),
          ),
        ]),
      ),
    );
  }
}
