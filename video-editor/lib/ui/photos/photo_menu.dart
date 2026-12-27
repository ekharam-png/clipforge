import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' show SingleActivator, ValueChanged, VoidCallback;

import '../../core/photos/photo_filter.dart';
import '../../core/photos/photo_library.dart';
import '../app_menu.dart';
import 'photo_bars.dart';
import 'photo_grid.dart' show colorName;
import 'photo_local.dart';
import 'photo_session.dart';

/// What the menus do that only the page itself can.
class PhotoMenuDoes {
  const PhotoMenuDoes({
    required this.openFolder,
    required this.save,
    required this.video,
    required this.hdr,
    required this.moveRejects,
    required this.leave,
    required this.copy,
    required this.paste,
    required this.crop,
    required this.parts,
    required this.spots,
    required this.recipe,
    required this.before,
    required this.zoom,
    required this.keywords,
  });
  final VoidCallback openFolder, save, video, hdr, moveRejects, leave;
  final VoidCallback copy, crop, parts, spots, before, zoom, keywords;
  final void Function({bool crop}) paste;
  final ValueChanged<AreaRecipe> recipe;
}

/// The menus while the Photos page is open: File (without Settings and
/// Exit), Edit, Photo, Mark and View. The keys are only shown; the page
/// answers them itself, so that a letter typed in a text box stays there.
/// A Mac's menu bar would take a key it shows, so there they are in the name.
List<MenuNode> photoMenus(PhotoSession? s, PhotoMenuDoes does,
    {TargetPlatform? platform, String back = 'Back to the start page'}) {
  final mac = (platform ?? defaultTargetPlatform) == TargetPlatform.macOS;
  // [no]: why it cannot be done now.
  MenuNode item(String id, String label, VoidCallback run,
      {SingleActivator? keys, String? no, bool? checked}) {
    final name = no != null
        ? '$label ($no)'
        : mac && keys != null
            ? '$label (${describeShortcut(keys)})'
            : label;
    return MenuNode.item(name,
        id: 'photo-$id',
        shortcut: mac ? null : keys,
        checked: checked,
        onSelected: no == null ? run : null);
  }

  SingleActivator ctrl(LogicalKeyboardKey k, {bool shift = false}) =>
      SingleActivator(k, control: !mac, meta: mac, shift: shift);
  SingleActivator plain(LogicalKeyboardKey k) => SingleActivator(k);
  const line = MenuNode.divider();

  final on = s?.targets ?? const [];
  final current = s?.current;
  final m = s?.marker;
  final marks = [for (final f in on) s!.marksOf(f)];
  final many = on.length > 1 ? ' on ${photoCount(on.length)}' : '';
  final pick = s?.folder == null
      ? 'open a folder first'
      : on.isEmpty
          ? 'select a photo first'
          : null;
  final one = s?.folder == null
      ? 'open a folder first'
      : current == null
          ? 'select a photo first'
          : null;
  final edit = one ??
      (s!.canShow(current!) ? s.cannotEdit(s.fileOf(current)) == null
          ? null
          : 'this photo cannot be edited' : 'this photo cannot be shown');
  final save = pick ??
      (on.any(s!.canSave) ? null : 'this photo cannot be shown');
  final paste = pick ?? (s!.copied == null ? 'copy the edits of a photo first' : null);
  final rejects = s?.rejected.length ?? 0;
  final view = s?.view;
  bool same(bool Function(PhotoMarks) f) => marks.isNotEmpty && marks.every(f);

  return [
    MenuNode.submenu('File', [
      item('open-folder', 'Open photo folder…', does.openFolder,
          keys: ctrl(LogicalKeyboardKey.keyO)),
      item('read-again', 'Read the folder again', () => s!.reload(),
          keys: plain(LogicalKeyboardKey.f5),
          no: s?.folder == null
              ? 'open a folder first'
              : s!.scanning
                  ? 'it is being read'
                  : null),
      line,
      item('save', 'Save as new JPEG…', does.save,
          keys: ctrl(LogicalKeyboardKey.keyS), no: save),
      item('video', 'Put in a video…', does.video, no: save),
      item(
          'hdr',
          on.length < 2
              ? 'HDR from several photos…'
              : 'HDR from ${photoCount(on.length)}…',
          does.hdr,
          no: on.length < 2 ? 'select 2 to 9 photos' : null),
      line,
      item(
          'move-rejects',
          rejects == 0
              ? 'Move the rejected photos to the ${s?.bin.name ?? 'Recycle Bin'}…'
              : 'Move ${photoCount(rejects)} to the ${s!.bin.name}…',
          does.moveRejects,
          no: rejects == 0
              ? 'none is rejected'
              : s!.scanning
                  ? 'the folder is being read'
                  : null),
      item('leave', back, does.leave),
    ]),
    MenuNode.submenu('Edit', [
      item('undo', m?.undoName == null ? 'Undo' : 'Undo: ${m!.undoName}',
          () => s!.undo(),
          keys: ctrl(LogicalKeyboardKey.keyZ),
          no: m?.canUndo ?? false ? null : 'nothing to undo'),
      item('redo', m?.redoName == null ? 'Redo' : 'Redo: ${m!.redoName}',
          () => s!.redo(),
          keys: ctrl(LogicalKeyboardKey.keyZ, shift: true),
          no: m?.canRedo ?? false ? null : 'nothing to redo'),
      line,
      item('copy', 'Copy the edits', does.copy,
          keys: ctrl(LogicalKeyboardKey.keyC),
          no: one ??
              (s!.editsOf(current!).isNone ? 'this photo has none' : null)),
      item('paste', 'Paste light and color$many', does.paste,
          keys: ctrl(LogicalKeyboardKey.keyV), no: paste),
      item('paste-all', 'Paste with the crop too$many',
          () => does.paste(crop: true),
          keys: ctrl(LogicalKeyboardKey.keyV, shift: true), no: paste),
      item('remove-edits', 'Remove the edits$many', () => s!.removeEdits(),
          no: pick ??
              (on.any((f) => !s!.editsOf(f).isNone) ? null : 'there are none')),
      line,
      item('select-all', 'Select all', () => s!.selectAll(),
          keys: ctrl(LogicalKeyboardKey.keyA),
          no: s?.folder == null
              ? 'open a folder first'
              : view != PhotoView.grid
                  ? 'go back to all photos first'
                  : null),
    ]),
    MenuNode.submenu('Photo', [
      item('edit', view == PhotoView.edit ? 'Close editing' : 'Edit',
          () => view == PhotoView.edit ? s!.showOne() : s!.showEdit(),
          keys: plain(LogicalKeyboardKey.keyE),
          no: one ?? (s!.canShow(current!) ? null : 'this photo cannot be shown')),
      item('before', 'Show it without the edits', does.before,
          keys: view == PhotoView.edit ? plain(LogicalKeyboardKey.keyB) : null,
          no: view == PhotoView.edit ? null : 'while editing'),
      line,
      // R, M and H mean this only while editing.
      item('crop', 'Crop and straighten', does.crop,
          keys: view == PhotoView.edit ? plain(LogicalKeyboardKey.keyR) : null,
          no: edit),
      item('parts', 'Parts', does.parts,
          keys: view == PhotoView.edit ? plain(LogicalKeyboardKey.keyM) : null,
          no: edit),
      item('spots', 'Spots', does.spots,
          keys: view == PhotoView.edit ? plain(LogicalKeyboardKey.keyH) : null,
          no: edit),
      line,
      for (final r in AreaRecipe.values)
        item('recipe-${r.name}', r.label, () => does.recipe(r), no: edit),
    ]),
    MenuNode.submenu('Mark', [
      for (final (n, key) in const [
        (5, LogicalKeyboardKey.digit5), (4, LogicalKeyboardKey.digit4), //
        (3, LogicalKeyboardKey.digit3), (2, LogicalKeyboardKey.digit2),
        (1, LogicalKeyboardKey.digit1), (0, LogicalKeyboardKey.digit0),
      ])
        item('stars-$n', n == 0 ? 'No stars' : n == 1 ? '1 star' : '$n stars',
            () => setStars(s!, n),
            keys: plain(key), no: pick, checked: same((m) => m.stars == n)),
      line,
      for (final c in PhotoColor.values)
        item('color-${c.name}', colorName(c), () => setColor(s!, c),
            no: pick, checked: same((m) => m.color == c)),
      line,
      item('reject', 'Reject', () => setRejected(s!, true),
          keys: plain(LogicalKeyboardKey.keyX),
          no: pick, checked: same((m) => m.rejected)),
      item('unreject', 'Clear the reject', () => setRejected(s!, false),
          keys: plain(LogicalKeyboardKey.keyU),
          no: pick ??
              (marks.any((m) => m.rejected) ? null : 'it is not rejected')),
      line,
      item('keywords', 'Keywords…', does.keywords, no: pick),
    ]),
    MenuNode.submenu('View', [
      item('view-all', 'All photos', () => s!.showGrid(),
          no: s?.folder == null ? 'open a folder first' : null,
          checked: view == PhotoView.grid),
      item('view-one', 'One large photo', () => s!.showOne(),
          no: one, checked: view == PhotoView.one),
      item('view-compare', 'Compare two photos', () => s!.compare(),
          keys: plain(LogicalKeyboardKey.keyC),
          no: one ??
              (s!.visible.length < 2 ? 'there is only one' : null),
          checked: view == PhotoView.compare),
      line,
      item('zoom', 'Zoom in, or the whole picture', does.zoom,
          keys: plain(LogicalKeyboardKey.keyZ),
          no: view == null || view == PhotoView.grid
              ? 'open one photo first'
              : null),
      line,
      item('show-everything', 'Show all, without "Show only"',
          () => s!.setFilter(const PhotoFilter()),
          no: s?.filter.isEmpty ?? true ? 'all are shown' : null),
    ]),
  ];
}
