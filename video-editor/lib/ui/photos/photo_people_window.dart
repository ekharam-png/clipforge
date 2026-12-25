// "People": looks for faces, asks who they are, and remembers it. A person
// is named once; then the other faces that look like them are offered, and
// the user says yes or no.

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/photos/photo_library.dart';
import '../../core/photos/photo_scan.dart';
import '../../media/photos/face_index.dart';
import '../../media/photos/photo_engine.dart';
import '../../media/photos/photo_reader.dart';
import '../services.dart';
import '../theme.dart';
import '../widgets.dart';
import 'photo_bars.dart';
import 'photo_people.dart';
import 'photo_pictures.dart';
import 'photo_session.dart';

/// "1 face", "3 faces".
String faceCount(int n) => n == 1 ? '1 face' : '$n faces';

/// Opens the window; [person]: at this one.
Future<void> showPeople(BuildContext context, PhotoSession s,
        {String? person}) =>
    showDialog<void>(
        context: context, builder: (_) => _People(session: s, person: person));

Future<void> renamePerson(
    BuildContext context, PhotoSession s, PhotoTag t) async {
  final name =
      await promptText(context, title: 'Rename ${t.name}', initial: t.name);
  if (name == null || name == t.name) return;
  if (!s.marker.renamePerson(t.id, name) && context.mounted) {
    sayInPhotos(context, '"$name" is somebody else already.');
  }
}

/// The name goes off every photo; Undo brings it back.
void deletePerson(PhotoSession s, String id) {
  s.marker.removePerson(id);
  s.setFilter(s.filter.copyWith(people: {...s.filter.people}..remove(id)));
}

class _People extends ConsumerStatefulWidget {
  const _People({required this.session, this.person});
  final PhotoSession session;
  final String? person;
  @override
  ConsumerState<_People> createState() => _PeopleState();
}

class _PeopleState extends ConsumerState<_People> {
  PhotoSession get s => widget.session;
  PhotoPeople get people => s.people;

  /// Null: the faces without a name.
  late String? _person = widget.person;

  /// Offered faces the user took the tick off.
  final Set<String> _off = {};
  String? _problem;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    unawaited(people.ready);
  }

  static String _key(SeenFace f) =>
      '${f.photo.id} ${f.face.at.map((v) => v.toStringAsFixed(4)).join(' ')}';

  void _show(String? person) => setState(() {
        _person = person;
        _off.clear();
      });

  Future<void> _chooseModel() async {
    final file = await ref.read(documentServiceProvider).pickFile(const ['onnx']);
    if (file == null || !mounted) return;
    setState(() {
      _checking = true;
      _problem = null;
    });
    var ok = false;
    try {
      ok = await people.useModel(file.path);
      if (!ok) _problem = 'This is another file, or not all of it. ClipForge did not use it.';
    } catch (_) {
      _problem = 'This file could not be read or copied. Is the disk full?';
    }
    if (mounted) setState(() => _checking = false);
    if (ok) unawaited(people.search());
  }

  /// Names the first face of [group]; the others are then offered.
  Future<void> _name(List<SeenFace> group) async {
    final name = await showDialog<String>(
        context: context,
        builder: (_) => _WhoIsThis(session: s, face: group.first));
    if (name == null) return;
    final person = await people.name([group.first], name);
    if (person != null && mounted) _show(person.id);
  }

  Future<void> _forget() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const ValueKey('people-forget-question'),
        title: const Text('Forget all faces and names?'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: const Text('ClipForge forgets every person, in all folders, '
              'and what the faces look like. Undo cannot bring them back. '
              'Your photos and all other marks stay as they are.'),
        ),
        actions: [
          TextButton(
              autofocus: true,
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('No, keep them')),
          FilledButton(
              key: const ValueKey('people-forget-yes'),
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Yes, forget them')),
        ],
      ),
    );
    if (yes != true) return;
    await people.forgetAll();
    if (mounted) _show(null);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([s, people]),
        builder: (context, _) {
          // The person may be gone (Undo, Delete).
          final person =
              s.marker.people.where((t) => t.id == _person).firstOrNull;
          return Dialog(
            key: const ValueKey('people'),
            insetPadding: const EdgeInsets.all(28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1100),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 12, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _head(),
                    const SizedBox(height: 8),
                    Expanded(
                      child: !people.loaded
                          ? const Center(child: CircularProgressIndicator())
                          : !people.hasModel
                              ? _needsModel()
                              : Row(
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    SizedBox(width: 220, child: _list(person)),
                                    const SizedBox(width: 16),
                                    Expanded(
                                        child: person == null
                                            ? _nameless()
                                            : _one(person)),
                                  ],
                                ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );

  Widget _head() {
    final all = s.photos.length, left = people.left.length;
    return Row(children: [
      Text('People', style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(width: 16),
      Expanded(
        child: Row(children: [
      if (people.loaded && people.hasModel) ...[
        Flexible(
          child: Text(
            key: const ValueKey('people-state'),
            [
              if (left == 0) 'Looked at every photo in this folder'
              else 'Looked at ${all - left} of ${photoCount(all)}',
              if (people.failed > 0) '${people.failed} could not be looked at',
            ].join(' · '),
            style: const TextStyle(color: AppColors.textDim),
          ),
        ),
        const SizedBox(width: 12),
        if (people.searching)
          TextButton(
              key: const ValueKey('people-stop'),
              onPressed: people.stop,
              child: const Text('Stop'))
        else if (left > 0)
          FilledButton(
              key: const ValueKey('people-search'),
              onPressed: people.search,
              child: const Text('Look for faces')),
      ],
        ]),
      ),
      IconButton(
          tooltip: undoTip('Undo', s.marker.undoName, 'Ctrl+Z'),
          onPressed: s.marker.canUndo ? s.undo : null,
          icon: const Icon(Icons.undo, semanticLabel: 'Undo')),
      if (people.loaded)
        PopupMenuButton<VoidCallback>(
          key: const ValueKey('people-more'),
          tooltip: 'More',
          onSelected: (f) => f(),
          itemBuilder: (_) => [
            PopupMenuItem(
                value: _forget,
                child: const Text('Forget all faces and names…')),
          ],
        ),
      IconButton(
          key: const ValueKey('people-close'),
          tooltip: 'Close',
          onPressed: () => Navigator.of(context).pop(),
          icon: const Icon(Icons.close, semanticLabel: 'Close')),
    ]);
  }

  Widget _needsModel() => Center(
        child: SingleChildScrollView(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                    'To tell people apart, ClipForge needs one more file (37 MB). '
                    'It does not come with the app, because its makers do not say '
                    'which photos they made it from. You need it only once.'),
                const SizedBox(height: 14),
                const Text('1. Open this address in your browser and press the '
                    'download button there:'),
                const SizedBox(height: 6),
                Row(children: [
                  const Expanded(
                    child: SelectableText(kFaceModelPage,
                        style: TextStyle(fontSize: 13, color: AppColors.textDim)),
                  ),
                  TextButton(
                      onPressed: () => Clipboard.setData(
                          const ClipboardData(text: kFaceModelPage)),
                      child: const Text('Copy')),
                ]),
                const SizedBox(height: 10),
                const Text('2. Show ClipForge the file:'),
                const SizedBox(height: 8),
                FilledButton.icon(
                  key: const ValueKey('people-model'),
                  onPressed: _checking || !PhotoEngine.available ? null : _chooseModel,
                  icon: const Icon(Icons.file_open_outlined, size: 18),
                  label: Text(_checking ? 'Checking…' : 'Choose the file…'),
                ),
                if (_problem != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(_problem!,
                        key: const ValueKey('people-problem'),
                        style: const TextStyle(color: AppColors.danger)),
                  ),
                const SizedBox(height: 18),
                const Text(
                    'Faces and names stay on this computer. Nothing is sent '
                    'anywhere, and nothing is written into your photos.',
                    style: TextStyle(color: AppColors.textDim)),
              ],
            ),
          ),
        ),
      );

  Widget _list(PhotoTag? now) {
    final nameless = people.groups.fold(0, (n, g) => n + g.length);
    Widget line(String key, String text, String detail, bool on, VoidCallback go) =>
        ListTile(
          key: ValueKey(key),
          dense: true,
          selected: on,
          title: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(detail),
          onTap: go,
        );
    return Material(
      type: MaterialType.transparency,
      child: ListView(children: [
        line('people-nameless', 'Without a name', faceCount(nameless),
            now == null, () => _show(null)),
        for (final t in s.marker.people)
          line(
              'people-${t.name}',
              t.name,
              [
                faceCount(people.named[t.id]?.length ?? 0),
                if (people.offers[t.id] case final asked?)
                  '${asked.length} to check',
              ].join(' · '),
              t.id == now?.id,
              () => _show(t.id)),
      ]),
    );
  }

  Widget _nameless() {
    final groups = people.groups;
    if (groups.isEmpty) {
      return Center(
          child: Text(people.searching || people.left.isNotEmpty
              ? 'No faces without a name so far.'
              : 'No faces without a name in this folder.'));
    }
    return ListView.builder(
      itemCount: groups.length,
      itemBuilder: (context, i) {
        final g = groups[i];
        return Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Row(children: [
            for (final f in g.take(5)) ...[
              _FaceTile(session: s, face: f),
              const SizedBox(width: 6),
            ],
            if (g.length > 5)
              Text('+${g.length - 5}',
                  style: const TextStyle(color: AppColors.textDim)),
            const SizedBox(width: 10),
            FilledButton.tonal(
                key: ValueKey('people-name-$i'),
                onPressed: () => _name(g),
                child: const Text('Who is this?')),
          ]),
        );
      },
    );
  }

  Widget _one(PhotoTag person) {
    final asked = people.offers[person.id] ?? const <SeenFace>[];
    final sure = people.named[person.id] ?? const <SeenFace>[];
    final yes = [for (final f in asked) if (!_off.contains(_key(f))) f];
    final no = [for (final f in asked) if (_off.contains(_key(f))) f];
    SliverGrid grid(List<SeenFace> faces, Widget Function(SeenFace) tile) =>
        SliverGrid.builder(
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 104, mainAxisSpacing: 6, crossAxisSpacing: 6),
          itemCount: faces.length,
          itemBuilder: (_, i) => tile(faces[i]),
        );
    final title = Theme.of(context).textTheme.titleMedium;
    return CustomScrollView(slivers: [
      if (asked.isNotEmpty) ...[
        SliverToBoxAdapter(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Is this ${person.name}?', style: title),
            const SizedBox(height: 4),
            const Text('Click a face that is somebody else, then press the button.',
                style: TextStyle(color: AppColors.textDim, fontSize: 13)),
            const SizedBox(height: 8),
          ]),
        ),
        grid(asked, (f) {
          final off = _off.contains(_key(f));
          return _FaceTile(
            key: ValueKey('people-offer ${f.photo.title}'),
            session: s,
            face: f,
            mark: off ? Icons.close : Icons.check,
            dim: off,
            tip: '${f.photo.title}: ${off ? 'not ' : ''}${person.name}',
            onTap: () => setState(
                () => off ? _off.remove(_key(f)) : _off.add(_key(f))),
          );
        }),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 22),
            child: Align(
              alignment: Alignment.centerLeft,
              child: FilledButton(
                key: const ValueKey('people-yes'),
                onPressed: () async {
                  if (no.isNotEmpty) await people.name(no, person.name, no: true);
                  if (yes.isNotEmpty) await people.name(yes, person.name);
                  _off.clear();
                },
                child: Text(yes.isEmpty
                    ? 'None of them is ${person.name}'
                    : 'Yes, ${faceCount(yes.length)} of ${person.name}'),
              ),
            ),
          ),
        ),
      ],
      SliverToBoxAdapter(
        child: Row(children: [
          Expanded(child: Text(person.name, style: title)),
          TextButton(
              key: const ValueKey('people-rename'),
              onPressed: () => renamePerson(context, s, person),
              child: const Text('Rename…')),
          TextButton(
              key: const ValueKey('people-delete'),
              onPressed: () {
                deletePerson(s, person.id);
                _show(null);
              },
              child: const Text('Delete the person')),
        ]),
      ),
      if (sure.isEmpty)
        const SliverToBoxAdapter(
            child: Text('Not in this folder.',
                style: TextStyle(color: AppColors.textDim)))
      else
        grid(
            sure,
            (f) => _FaceTile(
                  key: ValueKey('people-sure ${f.photo.title}'),
                  session: s,
                  face: f,
                  tip: '${f.photo.title}. Click: this is not ${person.name}',
                  onTap: () => people.name([f], person.name, no: true),
                )),
    ]);
  }
}

/// Asks for the name; people with a name already are one click.
class _WhoIsThis extends StatefulWidget {
  const _WhoIsThis({required this.session, required this.face});
  final PhotoSession session;
  final SeenFace face;
  @override
  State<_WhoIsThis> createState() => _WhoIsThisState();
}

class _WhoIsThisState extends State<_WhoIsThis> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _done([String? name]) {
    final v = (name ?? _text.text).trim();
    if (v.isNotEmpty) Navigator.of(context).pop(v);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        key: const ValueKey('people-who'),
        title: const Text('Who is this?'),
        content: SizedBox(
          width: 360,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              _FaceTile(session: widget.session, face: widget.face, side: 140),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('people-who-text'),
                controller: _text,
                autofocus: true,
                decoration: const InputDecoration(hintText: 'Name'),
                onSubmitted: _done,
              ),
              const SizedBox(height: 12),
              Wrap(spacing: 6, runSpacing: 6, children: [
                for (final t in widget.session.marker.people)
                  ActionChip(label: Text(t.name), onPressed: () => _done(t.name)),
              ]),
            ]),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel')),
          FilledButton(
              key: const ValueKey('people-who-save'),
              onPressed: _done,
              child: const Text('Save')),
        ],
      );
}

class _FaceTile extends StatelessWidget {
  const _FaceTile(
      {super.key,
      required this.session,
      required this.face,
      this.side = 96,
      this.mark,
      this.dim = false,
      this.tip,
      this.onTap});
  final PhotoSession session;
  final SeenFace face;
  final double side;
  final IconData? mark;
  final bool dim;
  final String? tip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Tooltip(
        message: tip ?? face.photo.title,
        child: InkWell(
          onTap: onTap,
          child: SizedBox.square(
            dimension: side,
            child: Stack(fit: StackFit.expand, children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Opacity(
                  opacity: dim ? .35 : 1,
                  child: Image(
                    image: _FacePicture(session.reader, face.photo.main, face.face.at),
                    fit: BoxFit.cover,
                    semanticLabel: 'A face in ${face.photo.title}',
                    errorBuilder: (_, _, _) =>
                        const ColoredBox(color: AppColors.panelHigh),
                  ),
                ),
              ),
              if (mark != null)
                Align(
                  alignment: Alignment.bottomRight,
                  child: CircleAvatar(
                    radius: 11,
                    backgroundColor: dim ? AppColors.danger : AppColors.accent,
                    child: Icon(mark, size: 15, color: Colors.white),
                  ),
                ),
            ]),
          ),
        ),
      );
}

/// Only the face, with some room around it: the whole photo does not stay
/// in the memory.
@immutable
class _FacePicture extends ImageProvider<_FacePicture> {
  _FacePicture(this.reader, this.file, this.at) : _place = at.join(' ');
  final PhotoReader reader;
  final PhotoFile file;
  final List<double> at;
  final String _place;
  static const double _side = 160;

  @override
  Future<_FacePicture> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_FacePicture key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(_load().then((i) => ImageInfo(image: i)));

  Future<ui.Image> _load() async {
    try {
      final jpeg = await reader.picture(file, minSide: 1920, when: ReadWhen.soon);
      if (jpeg == null || jpeg.isEmpty) throw const NoPicture();
      final photo = await decodePhoto(jpeg, 1920);
      final w = photo.width.toDouble(), h = photo.height.toDouble();
      final box = Rect.fromLTRB(at[0] * w, at[1] * h, at[2] * w, at[3] * h);
      final from =
          Rect.fromCenter(center: box.center, width: box.longestSide * 1.5, height: box.longestSide * 1.5);
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawImageRect(photo, from,
          const Rect.fromLTWH(0, 0, _side, _side), Paint()..filterQuality = FilterQuality.medium);
      final picture = recorder.endRecording();
      try {
        return await picture.toImage(_side.toInt(), _side.toInt());
      } finally {
        picture.dispose();
        photo.dispose();
      }
    } catch (_) {
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(this));
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is _FacePicture && other.file.stamp == file.stamp && other._place == _place;
  @override
  int get hashCode => Object.hash(file.stamp, _place);
}
