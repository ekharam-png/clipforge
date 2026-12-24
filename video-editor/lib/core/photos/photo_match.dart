// Finds the marks that belong to the photos in a folder. Pure Dart.
//
// A name alone is not enough: cameras start again at DSC_0001 and a memory
// card always has the same folder names, so the marks of an old shoot
// could land on new photos (and a "reject" could then send the wrong photo
// to the Recycle Bin). A record belongs to a photo when
//   1. it is in the same folder with the same name, and the file is
//      unchanged (size and time), has the same content, or was taken at
//      the same moment (it was saved again by another program); or
//   2. the content is the same, whatever it is called now, and there is
//      only one such photo.

import 'photo_library.dart';
import 'photo_scan.dart';

class PhotoMatches {
  /// Photo id -> record id.
  final Map<String, String> of = {};

  /// Photos that have to be read before it is known whether marks belong
  /// to them.
  final Set<String> unsure = {};
}

/// Matches [photos] with those of [records] that are in one of the folders
/// of [photos]. With [moved], the records may come from any folder (the
/// user said where a folder is now) and are matched by content; the same
/// name then only decides between equal photos.
PhotoMatches matchPhotos(
  List<Photo> photos,
  Iterable<PhotoRecord> records, {
  bool moved = false,
}) {
  final out = PhotoMatches();
  final dirs = {for (final f in photos) folderKey(f.dir)};
  final near = [
    for (final r in records)
      if (moved || dirs.contains(folderKey(r.dir))) r,
  ]
    // Two records for one place: the one with marks counts.
    ..sort((a, b) => (a.marks.isEmpty ? 1 : 0) - (b.marks.isEmpty ? 1 : 0));
  if (near.isEmpty) return out;
  final byPlace = <String, List<PhotoRecord>>{};
  for (final r in near) {
    (byPlace['${folderKey(r.dir)}|${r.key}'] ??= []).add(r);
  }
  final used = <String>{};

  // 1. Same place, and really the same photo.
  for (final photo in photos) {
    final here = byPlace['${folderKey(photo.dir)}|${photo.key}'] ?? const [];
    PhotoRecord? found;
    for (final strong in [true, false]) {
      found ??= here
          .where((r) => !used.contains(r.id) && _same(photo, r, strong: strong))
          .firstOrNull;
    }
    if (found != null) {
      out.of[photo.id] = found.id;
      used.add(found.id);
    }
  }

  // 2. The same content under another name or in another folder.
  final byPrint = <String, List<PhotoRecord>>{};
  for (final r in near) {
    if (used.contains(r.id)) continue;
    for (final f in r.files.values) {
      if (f.print != null) (byPrint[f.print!] ??= []).add(r);
    }
  }
  if (byPrint.isEmpty && !near.any((r) => !used.contains(r.id))) return out;
  final wanted = <String, List<Photo>>{};
  for (final photo in photos) {
    if (out.of.containsKey(photo.id)) continue;
    if (photo.files.any((f) => f.print == null)) {
      out.unsure.add(photo.id);
    }
    final records = {
      for (final f in photo.files) ...?byPrint[f.print],
    };
    for (final r in records) {
      (wanted[r.id] ??= []).add(photo);
    }
  }
  final byId = {for (final r in near) r.id: r};
  // Equal photos (copies): the one with the same name first.
  for (final sameName in [true, false]) {
    for (final e in wanted.entries) {
      if (used.contains(e.key)) continue;
      final free = [
        for (final photo in e.value)
          if (!out.of.containsKey(photo.id)) photo,
      ];
      final key = byId[e.key]!.key;
      final pick = sameName
          ? free.where((f) => f.key == key).toList()
          : free;
      if (pick.length != 1) continue;
      // Copies of one photo with different marks and new names: nobody can
      // tell which is which, so none of them gets marks by guess.
      if (!sameName &&
          wanted.entries.any((o) =>
              o.key != e.key &&
              !used.contains(o.key) &&
              o.value.contains(pick.single))) {
        continue;
      }
      out.of[pick.single.id] = e.key;
      used.add(e.key);
    }
  }
  out.unsure.removeAll(out.of.keys);
  return out;
}

/// [strong]: unchanged or the same content; else also "taken at the same
/// moment under the same name".
bool _same(Photo photo, PhotoRecord r, {required bool strong}) {
  for (final f in photo.files) {
    final known = r.files[f.kind];
    if (known == null) continue;
    if (known.size == f.size && known.modifiedMs == f.modifiedMs) {
      // Same size and time, but read and different: not the same photo.
      if (known.print == null || f.print == null || known.print == f.print) {
        return true;
      }
    }
    if (known.print != null && known.print == f.print) return true;
    if (!strong && known.taken != null && known.taken == f.taken) return true;
  }
  return false;
}
