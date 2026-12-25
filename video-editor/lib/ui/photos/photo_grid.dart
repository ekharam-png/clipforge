import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/photos/photo_edit.dart';
import '../../core/photos/photo_library.dart';
import '../../core/photos/photo_scan.dart';
import '../theme.dart';
import 'photo_pictures.dart';
import 'photo_session.dart';

/// The colors a photo can have, on the screen.
const Map<PhotoColor, Color> kPhotoColors = {
  PhotoColor.red: Color(0xFFE5534B),
  PhotoColor.yellow: Color(0xFFE3B341),
  PhotoColor.green: Color(0xFF57AB5A),
  PhotoColor.blue: Color(0xFF539BF5),
  PhotoColor.purple: Color(0xFFB083F0),
};

const Color kStarColor = Color(0xFFFFC94D);

String colorName(PhotoColor c) =>
    c.name[0].toUpperCase() + c.name.substring(1);

/// The small pictures of the open folder.
class PhotoGrid extends StatefulWidget {
  const PhotoGrid({super.key, required this.session, this.onColumns});
  final PhotoSession session;

  /// How many photos are in one row (for the up and down keys).
  final ValueChanged<int>? onColumns;

  @override
  State<PhotoGrid> createState() => _PhotoGridState();
}

class _PhotoGridState extends State<PhotoGrid> {
  static const double _tile = 210, _gap = 8, _pad = 12;
  final ScrollController _scroll = ScrollController();
  int _columns = 1;
  double _rowHeight = _tile;
  String? _shownFor;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Scrolls just enough that the current photo is in sight.
  void _follow() {
    final s = widget.session;
    final id = s.current?.id;
    if (id == null || id == _shownFor) return;
    _shownFor = id;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final at = s.currentIndex;
      if (at < 0) return;
      final top = _pad + (at ~/ _columns) * (_rowHeight + _gap);
      final view = _scroll.position.viewportDimension;
      final now = _scroll.offset;
      final to = top < now + _pad
          ? top - _pad
          : top + _rowHeight > now + view - _pad
              ? top + _rowHeight - view + _pad
              : now;
      if (to != now) _scroll.jumpTo(to.clamp(0, _scroll.position.maxScrollExtent));
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.session;
    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth - _pad * 2;
      _columns = ((wide + _gap) / (_tile + _gap)).ceil().clamp(1, 100);
      final width = (wide - _gap * (_columns - 1)) / _columns;
      _rowHeight = width * .75 + 46;
      widget.onColumns?.call(_columns);
      _follow();
      return Scrollbar(
        controller: _scroll,
        child: GridView.builder(
          key: const ValueKey('photo-grid'),
          controller: _scroll,
          padding: const EdgeInsets.all(_pad),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: _columns,
            crossAxisSpacing: _gap,
            mainAxisSpacing: _gap,
            mainAxisExtent: _rowHeight,
          ),
          itemCount: s.visible.length,
          itemBuilder: (context, i) {
            final photo = s.visible[i];
            return PhotoTile(
              key: ValueKey('photo ${photo.id}'),
              photo: photo,
              marks: s.marksOf(photo),
              edit: s.editOf(photo, s.fileOf(photo)),
              thumbs: s.thumbs,
              labels: s.marker.labels,
              selected: s.selected.contains(photo.id),
              current: s.current?.id == photo.id,
              onTap: () {
                final keys = HardwareKeyboard.instance;
                s.click(photo,
                    toggle: keys.isControlPressed || keys.isMetaPressed,
                    range: keys.isShiftPressed);
              },
              onOpen: () => s.showOne(photo),
            );
          },
        ),
      );
    });
  }
}

class PhotoTile extends StatefulWidget {
  const PhotoTile({
    super.key,
    required this.photo,
    required this.marks,
    required this.edit,
    required this.thumbs,
    required this.labels,
    required this.selected,
    required this.current,
    required this.onTap,
    required this.onOpen,
  });
  final Photo photo;
  final PhotoMarks marks;

  /// How the small picture looks.
  final PhotoEdit edit;
  final PhotoThumbs thumbs;
  final List<PhotoTag> labels;
  final bool selected, current;
  final VoidCallback onTap, onOpen;

  @override
  State<PhotoTile> createState() => _PhotoTileState();
}

class _PhotoTileState extends State<PhotoTile> {
  DateTime _tapped = DateTime(0);

  /// The first click selects at once; a double-click detector would make
  /// every click wait a third of a second.
  void _tap() {
    final now = DateTime.now();
    final twice = now.difference(_tapped) < const Duration(milliseconds: 350);
    _tapped = now;
    final keys = HardwareKeyboard.instance;
    if (twice &&
        !keys.isControlPressed &&
        !keys.isMetaPressed &&
        !keys.isShiftPressed) {
      widget.onOpen();
    } else {
      widget.onTap();
    }
  }

  @override
  Widget build(BuildContext context) {
    final photo = widget.photo, m = widget.marks;
    final names = [
      for (final l in widget.labels)
        if (m.labels.contains(l.id)) l.name,
    ];
    return Semantics(
      label: '${photo.title}, ${photo.isPair ? 'RAW and JPEG' : photo.raw != null ? 'RAW' : 'JPEG'}, '
          '${m.stars} stars${m.rejected ? ', rejected' : ''}'
          '${widget.edit.isNone ? '' : ', edited'}',
      selected: widget.selected,
      button: true,
      child: GestureDetector(
        onTap: _tap,
        child: Container(
          decoration: BoxDecoration(
            color: widget.selected ? const Color(0xFF2C3650) : AppColors.panel,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              width: 2,
              color: widget.current
                  ? AppColors.accent
                  : widget.selected
                      ? const Color(0xFF4A5D94)
                      : Colors.transparent,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(children: [
            Expanded(
              child: Stack(fit: StackFit.expand, children: [
                Opacity(
                  opacity: m.rejected ? .35 : 1,
                  child: PhotoThumb(
                      file: photo.main,
                      edit: widget.edit,
                      thumbs: widget.thumbs),
                ),
                if (m.rejected)
                  const Center(
                      child: Icon(Icons.close,
                          size: 44, color: AppColors.danger,
                          semanticLabel: 'Rejected')),
                Positioned(
                  right: 5,
                  top: 5,
                  child: _Badge(photo.isPair
                      ? 'RAW+JPEG'
                      : photo.raw != null
                          ? 'RAW'
                          : 'JPEG'),
                ),
              ]),
            ),
            SizedBox(
              height: 42,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(7, 3, 7, 3),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Row(children: [
                      Expanded(
                        child: Text(photo.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12)),
                      ),
                      if (m.color != null)
                        Container(
                          width: 11,
                          height: 11,
                          decoration: BoxDecoration(
                              color: kPhotoColors[m.color],
                              shape: BoxShape.circle),
                        ),
                    ]),
                    Row(children: [
                      if (m.stars > 0)
                        for (var i = 0; i < m.stars; i++)
                          const Icon(Icons.star, size: 13, color: kStarColor),
                      if (m.stars > 0) const SizedBox(width: 5),
                      Expanded(
                        child: Text(names.join(', '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 11, color: AppColors.textDim)),
                      ),
                      if (!widget.edit.isNone)
                        Icon(
                            key: ValueKey('edited ${photo.id}'),
                            Icons.tune,
                            size: 13,
                            color: AppColors.accent),
                      if (m.albums.isNotEmpty)
                        const Icon(Icons.photo_album_outlined,
                            size: 13, color: AppColors.textDim),
                    ]),
                  ],
                ),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(
            color: const Color(0xB3000000),
            borderRadius: BorderRadius.circular(4)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
          child: Text(text,
              style: const TextStyle(fontSize: 10, color: Colors.white)),
        ),
      );
}

/// The small picture of a file: a quiet square until it is there, a broken
/// picture when the file has nothing to show.
class PhotoThumb extends StatelessWidget {
  const PhotoThumb(
      {super.key,
      required this.file,
      required this.thumbs,
      this.edit = PhotoEdit.none});
  final PhotoFile file;
  final PhotoEdit edit;
  final PhotoThumbs thumbs;

  @override
  Widget build(BuildContext context) {
    final now = thumbs.now(file, edit);
    if (now != null) return _image(now);
    return FutureBuilder<String?>(
      key: ValueKey('${file.stamp}${edit.key}'),
      future: thumbs.get(file, edit),
      builder: (context, snapshot) => snapshot.data != null
          ? _image(snapshot.data!)
          : snapshot.connectionState == ConnectionState.done
              ? _broken
              // Just edited: as it was, until the new one is there.
              : switch (edit.isNone ? null : thumbs.now(file)) {
                  null => const SizedBox.expand(),
                  final before => _image(before),
                },
    );
  }

  Widget _image(String path) => Image.file(
        File(path),
        fit: BoxFit.contain,
        // Only when the photo itself stands in for its small picture.
        cacheWidth: path == file.path ? kThumbSide : null,
        gaplessPlayback: true,
        excludeFromSemantics: true,
        errorBuilder: (_, _, _) => _broken,
      );

  static const _broken = Center(
      child: Icon(Icons.broken_image_outlined,
          size: 32, color: AppColors.textDim,
          semanticLabel: 'Cannot be shown'));
}
