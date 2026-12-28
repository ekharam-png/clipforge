import 'package:material_ui/material_ui.dart';

import '../../core/photos/photo_filter.dart';
import '../../core/photos/photo_library.dart';
import '../../core/photos/photo_scan.dart';
import '../app_menu.dart' show shortcutText;
import '../editor/panel_sections.dart';
import '../theme.dart';
import '../widgets.dart';
import 'photo_edit_panel.dart' show copyEdits, pasteEdits;
import 'photo_grid.dart';
import 'photo_people_window.dart';
import 'photo_session.dart';

/// "1 photo", "3 photos".
String photoCount(int n) => n == 1 ? '1 photo' : '$n photos';
String fileCount(int n) => n == 1 ? '1 file' : '$n files';

/// The marks of the photos in [on], in one row of buttons.
class PhotoMarkBar extends StatelessWidget {
  const PhotoMarkBar(
      {super.key,
      required this.session,
      required this.onEdit,
      required this.onSave,
      required this.onVideo,
      required this.onHdr,
      required this.onSay,
      this.trailing = const []});
  final PhotoSession session;
  final VoidCallback onEdit, onSave, onVideo, onHdr;
  final ValueChanged<String> onSay;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) {
    final s = session;
    final on = s.targets;
    final marks = [for (final f in on) s.marksOf(f)];
    final none = on.isEmpty;
    final stars =
        marks.isEmpty ? 0 : marks.map((m) => m.stars).reduce((a, b) => a > b ? a : b);
    final sameStars = marks.every((m) => m.stars == stars);
    final rejected = marks.isNotEmpty && marks.every((m) => m.rejected);
    return Container(
      width: double.infinity,
      decoration: const BoxDecoration(
          color: AppColors.panel,
          border: Border(top: BorderSide(color: AppColors.outline))),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Material(
        type: MaterialType.transparency,
        child: Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            // Always as wide, so that the buttons stay where they are.
            SizedBox(
              width: 126,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(on.length > 1 ? 'Mark these photos' : 'Mark this photo',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleSmall),
                  Text(
                    key: const ValueKey('photo-targets'),
                    none
                        ? 'No photo selected'
                        : on.length == 1
                            ? on.single.title
                            : '${photoCount(on.length)} selected',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: AppColors.textDim, fontSize: 12),
                  ),
                ],
              ),
            ),
            Row(mainAxisSize: MainAxisSize.min, children: [
              for (var i = 1; i <= 5; i++)
                _Small(
                  key: ValueKey('mark-star-$i'),
                  tip: i == 1 ? '1 star (key 1)' : '$i stars (key $i)',
                  onTap: none
                      ? null
                      // The same number again takes the stars away.
                      : () => setStars(s, sameStars && stars == i ? 0 : i),
                  child: Icon(i <= stars ? Icons.star : Icons.star_border,
                      size: 24,
                      color: i <= stars
                          ? (sameStars ? kStarColor : kStarColor.withValues(alpha: .5))
                          : AppColors.textDim),
                ),
            ]),
            Row(mainAxisSize: MainAxisSize.min, children: [
              for (final c in PhotoColor.values)
                _Small(
                  key: ValueKey('mark-color-${c.name}'),
                  tip: colorName(c),
                  onTap: none ? null : () => setColor(s, c),
                  child: ColorDot(c, on: marks.isNotEmpty && marks.every((m) => m.color == c)),
                ),
            ]),
            TextButton.icon(
              key: const ValueKey('mark-reject'),
              style: markButton,
              onPressed: none ? null : () => setRejected(s, !rejected),
              icon: Icon(Icons.close,
                  size: 20, color: rejected ? AppColors.danger : null),
              label: Text(rejected ? 'Clear the reject (U)' : 'Reject (X)'),
            ),
            _TagMenu(session: s, album: false),
            _TagMenu(session: s, album: true),
            TextButton.icon(
              key: const ValueKey('mark-keywords'),
              style: markButton,
              onPressed: none ? null : () => showKeywords(context, s),
              icon: const Icon(Icons.sell_outlined, size: 18),
              label: const Text('Keywords…'),
            ),
            // Over a large picture Edit is at the top, and while editing
            // Save is under the sliders.
            if (s.view == PhotoView.grid)
              FilledButton.tonalIcon(
                key: const ValueKey('mark-edit'),
                style: _button,
                onPressed: s.current == null || !s.canShow(s.current!)
                    ? null
                    : onEdit,
                icon: const Icon(Icons.tune, size: 18),
                label: const Text('Edit (E)'),
              ),
            if (s.view != PhotoView.edit)
              Tooltip(
                message: shortcutText('Save as new JPEG… (Ctrl+S)'),
                child: FilledButton.tonalIcon(
                  key: const ValueKey('mark-save'),
                  style: _button,
                  onPressed: on.any(s.canSave) ? onSave : null,
                  icon: const Icon(Icons.save_alt, size: 18),
                  label: const Text('Save…'),
                ),
              ),
            _MoreMenu(
                session: s, onVideo: onVideo, onHdr: onHdr, onSay: onSay),
            ...trailing,
          ],
        ),
      ),
    );
  }
}

/// The buttons of the row that marks stand close, to fit in one row.
final markButton = TextButton.styleFrom(
    visualDensity: VisualDensity.compact,
    padding: const EdgeInsets.symmetric(horizontal: 8));
final _button = FilledButton.styleFrom(
    visualDensity: VisualDensity.compact,
    padding: const EdgeInsets.symmetric(horizontal: 14));

/// What else can be done with the selected photos.
class _MoreMenu extends StatelessWidget {
  const _MoreMenu(
      {required this.session,
      required this.onVideo,
      required this.onHdr,
      required this.onSay});
  final PhotoSession session;
  final VoidCallback onVideo, onHdr;
  final ValueChanged<String> onSay;

  @override
  Widget build(BuildContext context) {
    final s = session;
    final on = s.targets;
    final edited = on.any((f) => !s.editsOf(f).isNone);
    final current = s.current;
    final some = on.length > 1 ? ' on ${photoCount(on.length)}' : '';
    MenuItemButton item(String key, IconData icon, String text, String? keys,
            VoidCallback? run) =>
        MenuItemButton(
          key: ValueKey('edits-$key'),
          leadingIcon: Icon(icon, size: 18),
          trailingIcon: keys == null
              ? null
              : Text(shortcutText(keys),
                  style: const TextStyle(color: AppColors.textDim)),
          onPressed: run,
          child: Text(text),
        );
    return MenuAnchor(
      menuChildren: [
        item('video', Icons.movie_outlined, 'Put in a video…', null,
            on.any(s.canSave) ? onVideo : null),
        item('hdr', Icons.hdr_on_outlined,
            on.length < 2 ? 'HDR from several photos…' : 'HDR from ${photoCount(on.length)}…',
            null, on.length < 2 ? null : onHdr),
        const Divider(height: 9),
        item(
            'copy',
            Icons.copy,
            current == null ? 'Copy the edits' : 'Copy the edits of ${current.title}',
            'Ctrl+C',
            current == null || s.editsOf(current).isNone
                ? null
                : () => copyEdits(s, onSay)),
        item('paste', Icons.paste, 'Paste light and color$some', 'Ctrl+V',
            s.copied == null ? null : () => pasteEdits(s, onSay)),
        item(
            'paste-all',
            Icons.crop,
            'Paste with the crop too$some',
            'Ctrl+Shift+V',
            s.copied == null ? null : () => pasteEdits(s, onSay, crop: true)),
        item('remove', Icons.layers_clear_outlined, 'Remove the edits$some',
            null, edited ? s.removeEdits : null),
      ],
      builder: (context, menu, _) => Tooltip(
        message: 'Put in a video, HDR, copy and paste the edits',
        child: TextButton.icon(
          key: const ValueKey('mark-more'),
              style: markButton,
          onPressed: on.isEmpty
              ? null
              : () => menu.isOpen ? menu.close() : menu.open(),
          icon: const Icon(Icons.more_horiz, size: 18),
          label: const Text('More'),
        ),
      ),
    );
  }
}

Future<void> setStars(PhotoSession s, int n) => s.mark(
    s.targets,
    n == 0 ? 'No stars' : n == 1 ? '1 star' : '$n stars',
    (m) => m.withStars(n));

Future<void> setRejected(PhotoSession s, bool on) => s.mark(s.targets,
    on ? 'Reject' : 'Clear the reject', (m) => m.withRejected(on));

/// The color of all of them already: taken away.
Future<void> setColor(PhotoSession s, PhotoColor c) {
  final all = s.targets.every((f) => s.marksOf(f).color == c);
  return s.mark(s.targets, all ? 'No color' : '${colorName(c)} color',
      (m) => m.withColor(all ? null : c));
}

class ColorDot extends StatelessWidget {
  const ColorDot(this.color, {super.key, required this.on});
  final PhotoColor color;
  final bool on;
  @override
  Widget build(BuildContext context) => Container(
        width: 20,
        height: 20,
        decoration: BoxDecoration(
          color: kPhotoColors[color],
          shape: BoxShape.circle,
          border: Border.all(
              width: 3, color: on ? Colors.white : AppColors.panel),
        ),
      );
}

/// A color in the row that filters.
class _ColorSquare extends StatelessWidget {
  const _ColorSquare(this.color, {required this.on});
  final PhotoColor color;
  final bool on;
  @override
  Widget build(BuildContext context) => Container(
        width: 16,
        height: 16,
        decoration: BoxDecoration(
            color: kPhotoColors[color],
            borderRadius: BorderRadius.circular(3),
            border: on ? Border.all(width: 2, color: Colors.white) : null),
        child: on ? const Icon(Icons.check, size: 12, color: Colors.black) : null,
      );
}

class _Small extends StatelessWidget {
  const _Small({super.key, required this.tip, required this.onTap, required this.child});
  final String tip;
  final VoidCallback? onTap;
  final Widget child;
  @override
  Widget build(BuildContext context) => Tooltip(
        message: tip,
        child: InkResponse(
          onTap: onTap,
          radius: 18,
          child: Padding(
              padding: const EdgeInsets.all(3),
              child: Semantics(
                  label: tip,
                  button: true,
                  child: Opacity(opacity: onTap == null ? .4 : 1, child: child))),
        ),
      );
}

/// "Labels" / "Albums": a tick for each; a dash when only some of the
/// selected photos have it.
class _TagMenu extends StatelessWidget {
  const _TagMenu({required this.session, required this.album});
  final PhotoSession session;
  final bool album;

  @override
  Widget build(BuildContext context) {
    final s = session;
    final on = s.targets;
    final tags = album ? s.marker.albums : s.marker.labels;
    final what = album ? 'album' : 'label';
    Set<String> of(PhotoMarks m) => album ? m.albums : m.labels;
    return MenuAnchor(
      menuChildren: [
        for (final t in tags)
          () {
            final n = on.where((f) => of(s.marksOf(f)).contains(t.id)).length;
            return CheckboxMenuButton(
              key: ValueKey('mark-$what-${t.name}'),
              tristate: true,
              value: n == 0 ? false : n == on.length ? true : null,
              closeOnActivate: false,
              onChanged: (_) => setTag(s, t, on: n != on.length, album: album),
              child: Text(t.name),
            );
          }(),
        MenuItemButton(
          key: ValueKey('mark-new-$what'),
          leadingIcon: const Icon(Icons.add, size: 18),
          onPressed: () => newTag(context, s, album: album, use: true),
          child: Text('New $what…'),
        ),
      ],
      builder: (context, menu, _) => TextButton.icon(
        key: ValueKey('mark-${what}s'),
              style: markButton,
        onPressed: on.isEmpty
            ? null
            : () => menu.isOpen ? menu.close() : menu.open(),
        icon: Icon(
            album ? Icons.photo_album_outlined : Icons.label_outline,
            size: 18),
        label: Text(album ? 'Albums' : 'Labels'),
      ),
    );
  }
}

Future<void> setTag(PhotoSession s, PhotoTag t,
        {required bool on, required bool album}) =>
    s.mark(s.targets, '${on ? '' : 'Not '}"${t.name}"', (m) {
      final next = {...(album ? m.albums : m.labels)};
      on ? next.add(t.id) : next.remove(t.id);
      return album ? m.withAlbums(next) : m.withLabels(next);
    });

/// Asks for a name; with [use] the selected photos get it at once.
Future<void> newTag(BuildContext context, PhotoSession s,
    {required bool album, bool use = false}) async {
  final name = await promptText(context,
      title: album ? 'New album' : 'New label',
      initial: '',
      confirmLabel: 'Add');
  if (name == null) return;
  final tag = album ? s.marker.addAlbum(name) : s.marker.addLabel(name);
  if (tag != null && use) await setTag(s, tag, on: true, album: album);
}

Future<void> showKeywords(BuildContext context, PhotoSession s) =>
    showDialog<void>(
        context: context, builder: (_) => _KeywordsDialog(session: s));

class _KeywordsDialog extends StatefulWidget {
  const _KeywordsDialog({required this.session});
  final PhotoSession session;
  @override
  State<_KeywordsDialog> createState() => _KeywordsDialogState();
}

class _KeywordsDialogState extends State<_KeywordsDialog> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  late final List<Photo> _on = widget.session.targets;

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _add([String? word]) {
    final words = (word ?? _text.text)
        .split(RegExp('[,;]'))
        .map((w) => w.trim().replaceAll(RegExp(r'\s+'), ' '))
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.isEmpty) return;
    // "Sea" when "sea" exists already: the one that exists.
    final known = {
      for (final k in widget.session.marker.keywords) k.toLowerCase(): k,
    };
    final add = {for (final w in words) known[w.toLowerCase()] ?? w};
    if (word == null) _text.clear();
    _focus.requestFocus();
    widget.session.mark(_on, 'Keywords ${add.join(', ')}',
        (m) => m.withKeywords({...m.keywords, ...add}));
  }

  void _remove(String word) => widget.session.mark(_on, 'Not keyword $word',
      (m) => m.withKeywords({...m.keywords}..remove(word)));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.session,
        builder: (context, _) {
          final s = widget.session;
          final count = <String, int>{};
          for (final f in _on) {
            for (final k in s.marksOf(f).keywords) {
              count[k] = (count[k] ?? 0) + 1;
            }
          }
          final others = [
            for (final k in s.marker.keywords) if (!count.containsKey(k)) k,
          ];
          return AlertDialog(
            title: Text(_on.length == 1
                ? 'Keywords of ${_on.single.title}'
                : 'Keywords of ${photoCount(_on.length)}'),
            content: SizedBox(
              width: 440,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      key: const ValueKey('keyword-text'),
                      controller: _text,
                      focusNode: _focus,
                      autofocus: true,
                      decoration: InputDecoration(
                        hintText: 'Add a keyword; a comma between several',
                        suffixIcon: IconButton(
                            tooltip: 'Add',
                            icon: const Icon(Icons.add, semanticLabel: 'Add'),
                            onPressed: _add),
                      ),
                      onSubmitted: (_) => _add(),
                    ),
                    const SizedBox(height: 12),
                    Wrap(spacing: 6, runSpacing: 6, children: [
                      for (final e in count.entries)
                        InputChip(
                          label: Text(e.value == _on.length
                              ? e.key
                              : '${e.key} (${e.value})'),
                          onDeleted: () => _remove(e.key),
                          onPressed: e.value == _on.length
                              ? null
                              : () => _add(e.key),
                        ),
                    ]),
                    if (others.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      const Text('Used before',
                          style: TextStyle(color: AppColors.textDim)),
                      const SizedBox(height: 6),
                      Wrap(spacing: 6, runSpacing: 6, children: [
                        for (final k in others.take(40))
                          ActionChip(label: Text(k), onPressed: () => _add(k)),
                      ]),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              FilledButton(
                onPressed: () {
                  _add();
                  Navigator.of(context).pop();
                },
                child: const Text('Done'),
              ),
            ],
          );
        },
      );
}

/// Stars, colors, rejected and files; the lists at the left filter by
/// album, label and keyword.
class PhotoFilterBar extends StatelessWidget {
  const PhotoFilterBar({super.key, required this.session});
  final PhotoSession session;

  @override
  Widget build(BuildContext context) {
    final s = session;
    final f = s.filter;
    final m = s.marker;
    String nameOf(List<PhotoTag> tags, String id) =>
        tags.where((t) => t.id == id).firstOrNull?.name ?? '?';
    Widget chosen(String text, PhotoFilter without) => InputChip(
        label: Text(text), onDeleted: () => s.setFilter(without));
    Widget box(List<Widget> children) => Container(
          height: 32,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(
              border: Border.all(color: AppColors.outline),
              borderRadius: BorderRadius.circular(8)),
          child: Row(mainAxisSize: MainAxisSize.min, children: children),
        );
    // Looks different from the bar that marks: boxes with a thin line, blue
    // where something is chosen, squares for the colors.
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.filter_alt_outlined,
                size: 18,
                color: f.isEmpty ? AppColors.textDim : AppColors.accent),
            const SizedBox(width: 4),
            Text('Show only',
                style: TextStyle(
                    color: f.isEmpty ? AppColors.textDim : AppColors.accent)),
          ]),
          box([
            for (var i = 1; i <= 5; i++)
              _Small(
                key: ValueKey('filter-star-$i'),
                tip: i == 5 ? 'Only 5 stars' : '$i ${i == 1 ? 'star' : 'stars'} or more',
                onTap: () => s.setFilter(f.copyWith(
                    minStars: f.minStars == i ? 0 : i, unrated: false)),
                child: Icon(i <= f.minStars ? Icons.star : Icons.star_border,
                    size: 16,
                    color:
                        i <= f.minStars ? AppColors.accent : AppColors.textDim),
              ),
            const Text('or more ',
                style: TextStyle(color: AppColors.textDim, fontSize: 12)),
          ]),
          FilterChip(
            key: const ValueKey('filter-unrated'),
            labelPadding: const EdgeInsets.symmetric(horizontal: 2),
            label: const Text('No stars'),
            selected: f.unrated,
            onSelected: (v) =>
                s.setFilter(f.copyWith(unrated: v, minStars: 0)),
          ),
          box([
            for (final c in PhotoColor.values)
              _Small(
                key: ValueKey('filter-color-${c.name}'),
                tip: 'Only ${c.name}',
                onTap: () => s.setFilter(f.copyWith(colors: _flip(f.colors, c))),
                child: _ColorSquare(c, on: f.colors.contains(c)),
              ),
          ]),
          box([const SizedBox(width: 4), DropdownButtonHideUnderline(
            child: DropdownButton<RejectFilter>(
              key: const ValueKey('filter-rejected'),
              value: f.rejected,
              style: Theme.of(context).textTheme.labelLarge,
              isDense: true,
              focusColor: Colors.transparent,
              items: const [
                DropdownMenuItem(
                    value: RejectFilter.all, child: Text('Rejected: shown')),
                DropdownMenuItem(
                    value: RejectFilter.hide, child: Text('Rejected: hidden')),
                DropdownMenuItem(
                    value: RejectFilter.only, child: Text('Rejected: only these')),
              ],
              onChanged: (v) => s.setFilter(f.copyWith(rejected: v)),
            ),
          )]),
          for (final (v, name) in const [
            (PhotoFiles.rawAndJpeg, 'RAW+JPEG'),
            (PhotoFiles.rawOnly, 'RAW alone'),
            (PhotoFiles.jpegOnly, 'JPEG alone'),
          ])
            FilterChip(
              key: ValueKey('filter-files-${v.name}'),
              labelPadding: const EdgeInsets.symmetric(horizontal: 2),
              label: Text(name),
              selected: f.files.contains(v),
              onSelected: (_) => s.setFilter(f.copyWith(files: _flip(f.files, v))),
            ),
          for (final id in f.albums)
            chosen('Album: ${nameOf(m.albums, id)}',
                f.copyWith(albums: _flip(f.albums, id))),
          for (final id in f.people)
            chosen('Person: ${nameOf(m.people, id)}',
                f.copyWith(people: _flip(f.people, id))),
          for (final id in f.labels)
            chosen('Label: ${nameOf(m.labels, id)}',
                f.copyWith(labels: _flip(f.labels, id))),
          for (final k in f.keywords)
            chosen('Keyword: $k', f.copyWith(keywords: _flip(f.keywords, k))),
          if (!f.isEmpty)
            TextButton(
              key: const ValueKey('filter-clear'),
              onPressed: () => s.setFilter(const PhotoFilter()),
              child: const Text('Show all'),
            ),
        ],
      ),
    );
  }
}

Set<T> _flip<T>(Set<T> set, T v) =>
    set.contains(v) ? ({...set}..remove(v)) : {...set, v};

/// At the left: folders, albums, labels and keywords.
class PhotoSidebar extends StatelessWidget {
  const PhotoSidebar(
      {super.key,
      required this.session,
      required this.onOpen,
      required this.onFind,
      required this.onMoveRejects});
  final PhotoSession session;
  final VoidCallback onMoveRejects;
  final void Function(PhotoFolder) onOpen;

  /// "Where is it now?" for a folder that is gone.
  final void Function(PhotoFolder) onFind;

  @override
  Widget build(BuildContext context) {
    final s = session;
    final m = s.marker;
    final f = s.filter;
    final rejected = s.rejected.length;
    final open = s.folder == null ? null : folderKey(s.folder!.path);
    // How many photos of the open folder have each.
    final count = <String, int>{};
    for (final photo in s.photos) {
      final marks = s.marksOf(photo);
      for (final id in marks.albums.followedBy(marks.labels).followedBy(marks.people)) {
        count[id] = (count[id] ?? 0) + 1;
      }
      for (final k in marks.keywords) {
        count['keyword $k'] = (count['keyword $k'] ?? 0) + 1;
      }
    }
    Widget tags(List<PhotoTag> list, {required bool album}) => Column(children: [
          for (final t in list)
            _Line(
              key: ValueKey('${album ? 'album' : 'label'} ${t.name}'),
              icon: album ? Icons.photo_album_outlined : Icons.label_outline,
              text: t.name,
              count: count[t.id] ?? 0,
              on: (album ? f.albums : f.labels).contains(t.id),
              onTap: () => s.setFilter(album
                  ? f.copyWith(albums: _flip(f.albums, t.id))
                  : f.copyWith(labels: _flip(f.labels, t.id))),
              menu: {
                'Rename…': () => _rename(context, t, album: album),
                album ? 'Remove the album' : 'Remove the label': () {
                  m.removeTag(t.id, album: album);
                  s.setFilter(s.filter.copyWith(
                      albums: {...s.filter.albums}..remove(t.id),
                      labels: {...s.filter.labels}..remove(t.id)));
                },
              },
            ),
        ]);
    Widget part(String id, String title, List<Widget> children,
            {bool on = false, Widget? action}) =>
        PanelSection(
          id: 'photos.$id',
          title: title,
          side: 8,
          changed: on,
          changedTip: 'Only some photos are shown because of this list',
          action: action,
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children),
        );
    Widget add(String tip, VoidCallback run) => IconButton(
        tooltip: tip,
        visualDensity: VisualDensity.compact,
        icon: Icon(Icons.add, size: 18, semanticLabel: tip),
        onPressed: run);
    return Material(
      color: AppColors.panel,
      child: Column(children: [
        Expanded(child: ListView(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 16),
        children: [
          part('folders', 'Folders', [
            if (m.folders.isEmpty)
              const Padding(
                padding: EdgeInsets.all(8),
                child: Text('Folders you open are listed here.',
                    style: TextStyle(color: AppColors.textDim, fontSize: 12)),
              ),
            for (final folder in m.folders)
              _Line(
                key: ValueKey('folder ${folder.path}'),
                icon: s.lostFolders.contains(folder.path)
                    ? Icons.folder_off_outlined
                    : Icons.folder_outlined,
                text: folderName(folder.path),
                tip: folder.path,
                detail: s.lostFolders.contains(folder.path)
                    ? 'Not there. Where is it now?'
                    : null,
                on: folderKey(folder.path) == open,
                onTap: () => s.lostFolders.contains(folder.path)
                    ? onFind(folder)
                    : onOpen(folder),
                menu: {
                  'It moved: show me where…': () => onFind(folder),
                  'Take off this list (the marks stay)': () =>
                      m.forgetFolder(folder.path),
                },
              ),
          ]),
          part('albums', 'Albums', on: f.albums.isNotEmpty,
              action: add('New album', () => newTag(context, s, album: true)), [
            if (m.albums.isEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(8, 0, 8, 4),
                child: Text('None yet. A photo can be in several.',
                    style: TextStyle(color: AppColors.textDim, fontSize: 12)),
              ),
            tags(m.albums, album: true),
          ]),
          part('people', 'People', on: f.people.isNotEmpty,
              action: Tooltip(
                message: 'Find faces and name them',
                child: TextButton.icon(
                  key: const ValueKey('photos-people'),
                  style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 6)),
                  onPressed: () => showPeople(context, s),
                  icon: const Icon(Icons.face_outlined, size: 18),
                  label: const Text('Find faces',
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ), [
            if (m.people.isEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(8, 0, 8, 4),
                child: Text('Nobody has a name yet.',
                    style: TextStyle(color: AppColors.textDim, fontSize: 12)),
              ),
            for (final t in m.people)
              _Line(
                key: ValueKey('person ${t.name}'),
                icon: Icons.person_outline,
                text: t.name,
                count: count[t.id] ?? 0,
                on: f.people.contains(t.id),
                onTap: () =>
                    s.setFilter(f.copyWith(people: _flip(f.people, t.id))),
                menu: {
                  'Show the faces…': () => showPeople(context, s, person: t.id),
                  'Rename…': () => renamePerson(context, s, t),
                  'Delete the person': () => deletePerson(s, t.id),
                },
              ),
          ]),
          part('labels', 'Labels', on: f.labels.isNotEmpty,
              action: add('New label', () => newTag(context, s, album: false)),
              [tags(m.labels, album: false)]),
          if (m.keywords.isNotEmpty)
            part('keywords', 'Keywords',
                on: f.keywords.isNotEmpty, [
            for (final k in m.keywords)
              _Line(
                key: ValueKey('keyword $k'),
                icon: Icons.sell_outlined,
                text: k,
                count: count['keyword $k'] ?? 0,
                on: f.keywords.contains(k),
                onTap: () => s.setFilter(f.copyWith(keywords: _flip(f.keywords, k))),
              ),
          ]),
        ],
        )),
        if (rejected > 0)
          Padding(
            padding: const EdgeInsets.all(8),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.tonalIcon(
                key: const ValueKey('photos-move-rejects'),
                onPressed: s.scanning ? null : onMoveRejects,
                icon: const Icon(Icons.delete_outline, size: 18),
                label: Text(
                    'Move ${photoCount(rejected)} to the ${s.bin.name}…'),
              ),
            ),
          ),
      ]),
    );
  }

  Future<void> _rename(BuildContext context, PhotoTag t,
      {required bool album}) async {
    final name = await promptText(context,
        title: album ? 'Rename album' : 'Rename label', initial: t.name);
    if (name == null || name == t.name) return;
    if (!session.marker.renameTag(t.id, name, album: album) && context.mounted) {
      sayInPhotos(context, '"$name" is already there.');
    }
  }
}

/// One line about what just happened, over the lower edge of the picture:
/// narrow, and above the mark bar (the page's bottomNavigationBar), so that
/// no button is under it.
void sayInPhotos(BuildContext context, String text) =>
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
          behavior: SnackBarBehavior.floating,
          width: 440,
          content: Text(text)));

/// The last part of a folder's path.
String folderName(String path) {
  final parts = path.split(RegExp(r'[\\/]')).where((s) => s.isNotEmpty);
  return parts.isEmpty ? path : parts.last;
}

class _Line extends StatelessWidget {
  const _Line({
    super.key,
    required this.icon,
    required this.text,
    required this.on,
    required this.onTap,
    this.tip,
    this.detail,
    this.count,
    this.menu = const {},
  });
  final IconData icon;
  final String text;
  final String? tip, detail;
  final int? count;
  final bool on;
  final VoidCallback onTap;
  final Map<String, VoidCallback> menu;

  @override
  Widget build(BuildContext context) => Material(
        color: on ? const Color(0xFF2C3650) : Colors.transparent,
        borderRadius: BorderRadius.circular(6),
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.only(left: 8),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 34),
              child: Row(children: [
                Icon(icon, size: 18, color: AppColors.textDim),
                const SizedBox(width: 8),
                Expanded(
                  child: Tooltip(
                    message: tip ?? '',
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(text, maxLines: 1, overflow: TextOverflow.ellipsis),
                        if (detail != null)
                          Text(detail!,
                              style: const TextStyle(
                                  fontSize: 11, color: AppColors.accent)),
                      ],
                    ),
                  ),
                ),
                if ((count ?? 0) > 0)
                  Text('$count',
                      style: const TextStyle(
                          fontSize: 12, color: AppColors.textDim)),
                if (menu.isEmpty)
                  const SizedBox(width: 8)
                else
                  PopupMenuButton<VoidCallback>(
                    tooltip: 'More about $text',
                    iconSize: 16,
                    padding: EdgeInsets.zero,
                    icon: Icon(Icons.more_vert,
                        size: 16, semanticLabel: 'More about $text'),
                    onSelected: (f) => f(),
                    itemBuilder: (_) => [
                      for (final e in menu.entries)
                        PopupMenuItem(value: e.value, child: Text(e.key)),
                    ],
                  ),
              ]),
            ),
          ),
        ),
      );
}

/// "Ctrl+Z" in the words of this computer.
String undoTip(String what, String? name, String keys) =>
    '${name == null ? what : '$what: $name'} (${shortcutText(keys)})';
