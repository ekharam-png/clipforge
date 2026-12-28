// The photo tools (1.18): list_photos, look_at_photos, edit_photos,
// mark_photos, undo_photo_change, save_photos. They work on the same marks
// and edits as the Photos page of the app (lib/media/photos/photo_desk.dart)
// and refuse to change them while that page is open. A photo file itself is
// never changed, moved or deleted, and there is no tool that could. Part of
// tools.dart.
part of 'tools.dart';

const int _maxLooks = 6;

final Map<String, dynamic> _photoPaths = {
  'type': 'array',
  'items': {'type': 'string'},
  'minItems': 1,
  'description': 'Full paths of the photos (from list_photos). A RAW and a '
      'JPEG with the same name are ONE photo; either path means it.',
};

final Map<String, dynamic> _photoAdjust = {
  'type': 'object',
  'description': 'Sliders, -100..100 (exposure -5..5 stops), 0 = nothing. '
      'Absolute: 20 sets the slider to 20, whatever it was; sliders left out '
      'stay. Names: ${[for (final a in PhotoAdjust.values) if (!a.onlyInAreas) a.name].join(', ')}. '
      'clarity to the left (minus) is softer. temperature plus = warmer, tint '
      'plus = pinker.',
};

const String _photoNote =
    ' The Photos page must be closed in the app. The photo files themselves '
    'are never changed.';

String? _s(Map<String, dynamic> a, String key) {
  final v = (a[key] as String?)?.trim();
  return v == null || v.isEmpty ? null : v;
}

extension _PhotoTools on ClipForgeTools {
  List<ToolDef> get _photoToolDefs => [
        ToolDef(
          name: 'list_photos',
          title: 'List photos',
          description:
              'The photos on the Photos page of ClipForge. Without `folder`: '
              'the folders the user opened there (only those can be used). '
              'With `folder`: its photos with stars, color, labels, albums, '
              'keywords, rejected or not, and their edits. Can filter; page '
              'by page.',
          properties: {
            'folder': _str('Full path of a folder.'),
            'inside': _bool('true: also the folders inside it.'),
            'min_stars': _int('Only photos with at least this many stars.', min: 0, max: 5),
            'color': _str('Only this color.', values: [for (final c in PhotoColor.values) c.name]),
            'label': _str('Only photos with this label.'),
            'album': _str('Only photos in this album.'),
            'keyword': _str('Only photos with this keyword.'),
            'edited': _bool('true: only edited ones; false: only unedited ones.'),
            'rejected': _bool('true: only rejected ones. Default false: without them.'),
            'offset': _int('First photo to list. Default 0.', min: 0),
            'limit': _int('How many. Default 60.', min: 1, max: 300),
          },
          readOnly: true,
          idempotent: true,
          handler: _listPhotos,
        ),
        ToolDef(
          name: 'look_at_photos',
          title: 'Look at photos',
          description:
              'Shows you small copies of 1 to $_maxLooks photos as they are '
              'edited now (with `before` also without the edits), so that you '
              'can judge them. The small copies become part of this '
              'conversation, like a picture the user attaches: look only at '
              'photos the user asked about.',
          properties: {
            'paths': _photoPaths,
            'before': _bool('true: each photo also without its edits.'),
            'side': _int('Long side in pixels, 256..1600. Default 1024 for '
                'one photo, 640 for more.', min: 256, max: 1600),
          },
          required: const ['paths'],
          readOnly: true,
          idempotent: true,
          handler: _lookAtPhotos,
        ),
        ToolDef(
          name: 'edit_photos',
          title: 'Edit photos',
          description:
              'Edits one photo or many the same way, as ONE undo step, and '
              'shows you the first one before and after. Light and color '
              '(`adjust`), crop, turning, straightening, parts of the photo '
              'with sliders of their own (`parts`), spots to remove (`spots`), '
              'things to put in twice (`copies`). '
              'The user sees the same edits on the Photos page and can change '
              'or undo them there. Places are fractions (0..1) from the left '
              'and the top of the picture as look_at_photos shows it. Start '
              'mild: 10 to 40 is a lot for most sliders.$_photoNote',
          properties: {
            'paths': _photoPaths,
            'adjust': _photoAdjust,
            'copy_from': _str('Path of a photo whose light and color these '
                'photos get first (not its crop, parts and spots).'),
            'crop_shape': _str('The largest crop of this shape around the '
                'middle: "original", "1:1", "4:5", "5:4", "3:2", "2:3", "4:3", '
                '"3:4", "16:9", "9:16"; "none" shows the whole photo again.',
                values: const ['none', 'original', '1:1', '4:5', '5:4', '3:2', '2:3', '4:3', '3:4', '16:9', '9:16']),
            'crop_box': _box('Keep only this part of the picture as it is '
                'shown now: [left, top, right, bottom].'),
            'turn': _int('Quarter turns to the right, added to what is there: '
                '-1, 1 or 2.', min: -1, max: 2),
            'angle': _num('Straighten: degrees to the right, -45..45 '
                '(absolute).', min: -45, max: 45),
            'auto_level': _bool('true: find the horizon or walls and '
                'straighten by them.'),
            'parts': {
              'type': 'array',
              'items': {'type': 'object'},
              'description': 'New parts of the photo, each {kind, adjust, '
                  'name?, box?, from?, to?, invert?}. kind "sky" (found by '
                  'itself), "grass", "snow" (also by themselves), "subject" (what stands out inside `box`, e.g. a '
                  'person; draw the box a little larger), "background" '
                  '(everything but the subject in `box`), "circle" (fills '
                  '`box`, soft edge), "gradient" (full at `from` [x, y], '
                  'fades out at `to`). adjust: as above, and here also '
                  '"sharpness" and "blur" (0..100, e.g. 40 behind a person).',
            },
            'clear_parts': _bool('true: takes all parts away first.'),
            'spots': {
              'type': 'array',
              'items': {'type': 'object'},
              'description': 'Spots to cover with what is around them, each '
                  '{x, y, size?}; size is the width as a fraction of the long '
                  'side of the photo (default 0.02, at most 0.2). `rebuild` '
                  'true: for larger things, built from the surroundings.',
            },
            'copies': {
              'type': 'array',
              'items': {'type': 'object'},
              'description': 'Things to put into the photo once more, each '
                  '{box, to, blend?}: what is in `box` [left, top, right, '
                  'bottom] is seen again with its middle at `to` [x, y]. What '
                  'is around the thing comes along, so choose a place that '
                  'looks alike; `blend` true takes on the light there. To '
                  'MOVE a thing, also remove it with `spots`.',
            },
            'clear_spots': _bool('true: brings all removed spots back and '
                'takes all copies away first.'),
            'edit_file': _str('For photos with both files: edit the "raw" '
                '(more in the dark and bright parts) or the "jpeg" (default).',
                values: const ['raw', 'jpeg']),
            'reset': _bool('true: takes ALL edits away first.'),
            'show': _bool('false: do not show before and after.'),
          },
          required: const ['paths'],
          handler: _editPhotos,
        ),
        ToolDef(
          name: 'mark_photos',
          title: 'Give photos stars, colors, labels, albums or keywords',
          description:
              'Marks photos on the Photos page, as one undo step. Rejecting '
              'only marks a photo; nothing is deleted, and only the user can '
              'move rejected photos to the Recycle Bin, in the app.$_photoNote',
          properties: {
            'paths': _photoPaths,
            'stars': _int('0..5.', min: 0, max: 5),
            'color': _str('A color, or "none".',
                values: ['none', for (final c in PhotoColor.values) c.name]),
            'rejected': _bool('true: rejected, false: not.'),
            'add_labels': _names('Labels to add (made when new).'),
            'remove_labels': _names('Labels to take off.'),
            'add_albums': _names('Albums to put them in (made when new).'),
            'remove_albums': _names('Albums to take them out of.'),
            'add_keywords': _names('Keywords to add.'),
            'remove_keywords': _names('Keywords to take off.'),
          },
          required: const ['paths'],
          handler: _markPhotos,
        ),
        ToolDef(
          name: 'undo_photo_change',
          title: 'Undo (or redo) the last change to photos',
          description:
              'Takes back the last change of marks or edits on the Photos '
              'page, or with redo true brings it back. It is the same list as '
              'Ctrl+Z on that page, so it can also be something the user did: '
              'the answer says what it was; `expected` guards against '
              'that.$_photoNote',
          properties: {
            'redo': _bool('true: redo.'),
            'expected': _str('Only when the last step has this name (the '
                'editing tools tell the name of their step).'),
          },
          handler: _undoPhotoChange,
        ),
        ToolDef(
          name: 'save_photos',
          title: 'Save edited photos as new JPEG files',
          description:
              'Makes new JPEG files of photos with their edits. Never writes '
              'over a file. "social": at most 2048 pixels, for Facebook and '
              'Instagram; "full": every pixel. Can also put them at the end '
              'of a video project (`project_id`), as photos in the video. '
              'With `hdr` the photos become ONE new photo: for 2 to '
              '${PhotoEngine.mostTogether} photos of the same scene, taken one after the other '
              'darker and brighter.',
          properties: {
            'paths': _photoPaths,
            'to_folder': _str('Full path of the folder for the new files. It '
                'is made when it is not there. Not a folder with the '
                'originals. With project_id it can be left out: then they '
                'go into a folder of the project.'),
            'size': _str('Default "social"; for a video "full" is made at '
                'most 3840 pixels.', values: const ['social', 'full']),
            'hdr': _bool('Put the photos together to one, with the dark and '
                'the bright parts showing. Their edits are not used. '
                'Default false.'),
            'project_id': _str('Also add them to this video project.'),
            'photo_duration_ms': _int('In the video: how long each is shown, in ms. '
                'Default $kDefaultPhotoMs.', min: 100, max: 60000),
          },
          required: const ['paths'],
          handler: _savePhotos,
        ),
      ];

  static Map<String, dynamic> _names(String description) => {
        'type': 'array',
        'items': {'type': 'string'},
        'description': description,
      };
  static Map<String, dynamic> _box(String description) => {
        'type': 'array',
        'items': {'type': 'number'},
        'description': description,
      };

  String get _photoDir => p.join(speechRoot, 'photos');

  /// Runs [f] with the photo library, one call at a time, and says what
  /// went wrong in plain words.
  Future<T> _desk<T>(
      {required bool write,
      required Future<T> Function(PhotoDesk desk) f}) async {
    if (!findPhotoEngine()) {
      throw ToolError('This helper cannot show or edit photos. Start '
          'ClipForge once on this computer (Windows or Mac), then start '
          'Claude again: the app puts what is missing in place.');
    }
    final engine = PhotoEngine();
    PhotoDesk? desk;
    try {
      desk = await PhotoDesk.open(_photoDir, engine, write: write, isAlive: isAlive);
      return await f(desk);
    } on PhotoDeskError catch (e) {
      throw ToolError(e.message);
    } on PhotoEngineError catch (e) {
      throw ToolError(e.message);
    } finally {
      desk?.close();
      await engine.close();
    }
  }

  /// The light and color of an edited photo as settings of a clip.
  Future<ClipLook> _photoLook(String path) =>
      _desk(write: false, f: (desk) async {
        final d = desk.photo(path);
        final look = await lookOfPhoto(desk.engine, d.file, d.edit);
        if (look.isNone) {
          throw ToolError('${d.photo.title} has no edits of light and color.');
        }
        return look;
      });

  List<DeskPhoto> _photosOf(PhotoDesk desk, Map<String, dynamic> a, {int max = 500}) {
    final paths = [for (final v in a['paths'] as List) '$v'];
    if (paths.isEmpty) throw ToolError('paths is empty.');
    final out = <String, DeskPhoto>{};
    for (final path in paths) {
      final d = desk.photo(path);
      out[d.photo.id] = d;
    }
    if (out.length > max) throw ToolError('At most $max photos at once.');
    return [...out.values];
  }

  Map<String, dynamic> _photoJson(PhotoDesk desk, DeskPhoto d) {
    final m = d.marks;
    String nameOf(String id, List<PhotoTag> tags) =>
        tags.where((t) => t.id == id).firstOrNull?.name ?? id;
    return {
      'path': d.photo.main.path,
      if (d.photo.isPair) 'raw_path': d.photo.raw!.path,
      if (d.photo.isPair && d.file.kind == PhotoKind.raw) 'edited_file': 'raw',
      if (m.stars > 0) 'stars': m.stars,
      if (m.color != null) 'color': m.color!.name,
      if (m.rejected) 'rejected': true,
      if (m.labels.isNotEmpty)
        'labels': [for (final id in m.labels) nameOf(id, desk.marker.labels)],
      if (m.albums.isNotEmpty)
        'albums': [for (final id in m.albums) nameOf(id, desk.marker.albums)],
      if (m.keywords.isNotEmpty) 'keywords': m.keywords.toList(),
      if (!d.edit.isNone) 'edit': _editJson(d.edit),
      if (d.editsLeft)
        'note': 'It was edited as ${m.fileOf(d.photo).kind == PhotoKind.raw ? 'JPEG' : 'RAW'}; '
            'that file is gone, so the edits do not show.',
    };
  }

  /// The edit without the long lists of what was found and painted.
  Map<String, dynamic> _editJson(PhotoEdit e) => {
        for (final a in PhotoAdjust.values)
          if (e.value(a) != 0) a.name: e.value(a),
        if (e.turns != 0) 'quarter_turns': e.turns,
        if (e.angle != 0) 'angle': e.angle,
        if (e.crop != null) 'crop': [for (final v in e.crop!.toJson()) double.parse(v.toStringAsFixed(3))],
        if (e.areas.isNotEmpty)
          'parts': [
            for (final a in e.areas)
              {
                'kind': a.kind.name,
                if (a.name.isNotEmpty) 'name': a.name,
                if (a.inverted) 'invert': true,
                if (a.off) 'off': true,
                'adjust': {for (final v in a.values.entries) v.key.name: v.value},
              },
          ],
        if (e.spots.where((s) => !s.copy).length case final n when n > 0)
          'spots': n,
        if (e.spots.where((s) => s.copy).length case final n when n > 0)
          'copies': n,
      };

  Future<ToolResult> _listPhotos(Map<String, dynamic> a, ToolCall call) =>
      _desk(write: false, f: (desk) async {
        final folder = _s(a, 'folder');
        final marker = desk.marker;
        if (folder == null) {
          final list = [
            for (final f in marker.folders)
              {'folder': f.path, 'inside': f.subfolders, 'there': Directory(f.path).existsSync()},
          ];
          return ToolResult(
              list.isEmpty
                  ? 'No folder has been opened on the Photos page yet.'
                  : 'Folders on the Photos page, last used first:\n'
                      '${list.map((f) => '- ${f['folder']}${f['there'] == true ? '' : ' (not there now)'}').join('\n')}\n'
                      'Call list_photos with one of them as `folder`.',
              structured: {
                'folders': list,
                'labels': [for (final t in marker.labels) t.name],
                'albums': [for (final t in marker.albums) t.name],
              });
        }
        if (!p.isAbsolute(folder)) throw ToolError('folder must be a full path.');
        String? tag(String key, List<PhotoTag> tags) {
          final name = _s(a, key);
          if (name == null) return null;
          final t = tags.where((t) => t.name.toLowerCase() == name.trim().toLowerCase()).firstOrNull;
          if (t == null) {
            throw ToolError('There is no $key "$name". There are: '
                '${tags.map((t) => t.name).join(', ')}.');
          }
          return t.id;
        }

        final label = tag('label', marker.labels), album = tag('album', marker.albums);
        final stars = ClipForgeTools._i(a, 'min_stars') ?? 0, color = _s(a, 'color');
        final word = _s(a, 'keyword')?.trim().toLowerCase();
        final edited = a['edited'] as bool?, rejected = a['rejected'] == true;
        final all = desk.folder(folder, inside: a['inside'] == true);
        final fit = [
          for (final d in all)
            if (d.marks case final m
                when m.rejected == rejected &&
                    m.stars >= stars &&
                    (color == null || m.color?.name == color) &&
                    (label == null || m.labels.contains(label)) &&
                    (album == null || m.albums.contains(album)) &&
                    (word == null || m.keywords.any((k) => k.toLowerCase() == word)) &&
                    (edited == null || edited != d.edit.isNone))
              d,
        ];
        final from = ClipForgeTools._i(a, 'offset') ?? 0, limit = ClipForgeTools._i(a, 'limit') ?? 60;
        final page = fit.skip(from).take(limit).toList();
        final json = [for (final d in page) _photoJson(desk, d)];
        String line(Map<String, dynamic> j) {
          final more = [
            for (final e in j.entries)
              if (e.key != 'path' && e.key != 'raw_path')
                e.key == 'edit' ? 'edited' : e.key == 'rejected' ? 'rejected' : '${e.key} ${e.value is List ? (e.value as List).join(', ') : e.value}',
            if (j.containsKey('raw_path')) 'RAW too',
          ];
          return '- ${j['path']}${more.isEmpty ? '' : ' (${more.join('; ')})'}';
        }

        return ToolResult(
            '${fit.length} of ${all.length} photos in $folder'
            '${page.length < fit.length ? ', ${from + 1} to ${from + page.length} here (offset / limit for more)' : ''}'
            '${page.isEmpty ? '.' : ':\n${json.map(line).join('\n')}'}',
            structured: {'photos': json, 'matching': fit.length, 'in_folder': all.length});
      });

  Future<ToolResult> _lookAtPhotos(Map<String, dynamic> a, ToolCall call) =>
      _desk(write: false, f: (desk) async {
        final on = _photosOf(desk, a, max: _maxLooks);
        final before = a['before'] == true;
        // One answer has to stay small enough for Claude to take.
        final count = on.length * (before ? 2 : 1);
        final side = math.min(ClipForgeTools._i(a, 'side') ?? (on.length == 1 ? 1024 : 640),
            1600 ~/ math.sqrt(count));
        final pictures = <(String, Uint8List)>[];
        for (final d in on) {
          final e = d.edit;
          if (before && !e.isNone) {
            pictures.add(('${d.photo.title}, before', await desk.picture(d, PhotoEdit.none, side: side)));
          }
          pictures.add((
            '${d.photo.title}${e.isNone ? '' : before ? ', after' : ', as edited'}',
            await desk.picture(d, e, side: side)
          ));
        }
        return ToolResult(
            '${on.length == 1 ? on.single.photo.title : '${on.length} photos'}, '
            'in the order of the pictures below.',
            pictures: pictures,
            structured: {'photos': [for (final d in on) _photoJson(desk, d)]});
      });

  PhotoEdit _adjusted(PhotoEdit e, Object? adjust) {
    for (final MapEntry(key: a, value: v) in _sliders(adjust, part: false).entries) {
      e = e.withValue(a, v);
    }
    return e;
  }

  Map<PhotoAdjust, double> _sliders(Object? adjust, {required bool part}) {
    if (adjust == null) return const {};
    if (adjust is! Map) throw ToolError('adjust must be an object, like {"shadows": 20}.');
    final out = <PhotoAdjust, double>{};
    for (final e in adjust.entries) {
      final a = PhotoAdjust.values.asNameMap()['${e.key}'];
      if (a == null) {
        throw ToolError('There is no slider "${e.key}". There are: '
            '${[for (final a in PhotoAdjust.values) if (part || !a.onlyInAreas) a.name].join(', ')}.');
      }
      if (a.onlyInAreas && !part) {
        throw ToolError('"${a.name}" works only on a part of the photo: put it into `parts`.');
      }
      final v = e.value;
      if (v is! num || !v.isFinite || v.abs() > a.max) {
        throw ToolError('"${a.name}" goes from -${a.max.toInt()} to ${a.max.toInt()} (got ${e.value}).');
      }
      out[a] = v.toDouble();
    }
    return out;
  }

  static List<double> _numbers(Object? v, int n, String what) {
    if (v is! List || v.length != n || v.any((x) => x is! num || !x.isFinite || x < 0 || x > 1)) {
      throw ToolError('$what must be $n numbers from 0 to 1.');
    }
    return [for (final x in v) (x as num).toDouble()];
  }

  static CropBox _cropBox(Object? v, String what) {
    final n = _numbers(v, 4, what);
    if (n[2] - n[0] < .01 || n[3] - n[1] < .01) {
      throw ToolError('$what must be [left, top, right, bottom] with some room inside.');
    }
    return CropBox(n[0], n[1], n[2], n[3]);
  }

  Future<PhotoEdit> _partsAndSpots(PhotoDesk desk, DeskPhoto d, PhotoFile file,
      PhotoEdit e, Map<String, dynamic> a, List<String> notes) async {
    final parts = a['parts'] as List? ?? const [], spots = a['spots'] as List? ?? const [];
    final copies = a['copies'] as List? ?? const [];
    if (parts.isEmpty && spots.isEmpty && copies.isEmpty) return e;
    final size = await desk.frameOf(file);
    final map = PhotoMap(e, size);
    for (final v in parts) {
      final part = (v as Map).cast<String, dynamic>();
      final kind = part['kind'];
      final values = _sliders(part['adjust'], part: true);
      if (values.isEmpty) throw ToolError('Every part needs `adjust`, like {"exposure": -0.5}.');
      final name = part['name'] is String ? (part['name'] as String).trim() : '';
      final invert = part['invert'] == true;
      PhotoArea? area;
      switch (kind) {
        case 'sky' || 'grass' || 'snow' || 'subject' || 'background':
          final what = AreaKind.values.asNameMap()[kind] ?? AreaKind.subject;
          final box = what != AreaKind.subject
              ? null
              : PhotoDesk.onPhoto(e, size, _cropBox(part['box'], 'box of a $kind'));
          final found = await desk.engine.select(file, what: what, around: box);
          if (found == null) {
            notes.add('${d.photo.title}: ${box == null ? 'no $kind was found' : 'nothing stands out in that box'}');
            continue;
          }
          area = PhotoArea(
              id: e.nextArea,
              kind: what,
              name: name.isEmpty && kind == 'background' ? 'Background' : name,
              found: found,
              inverted: (kind == 'background') != invert,
              values: values);
        case 'circle':
          final box = _cropBox(part['box'], 'box of a circle');
          final (x, y) = map.toPhoto(box.centerX, box.centerY);
          // Radii in parts of the long side; the angle undoes the turning.
          final f = size.turnedBy(e.turns);
          final c = e.fitted(size).crop ?? CropBox.all;
          final long = math.max(size.width, size.height);
          area = PhotoArea(
              id: e.nextArea,
              kind: AreaKind.radial,
              name: name,
              shape: [
                x, y, //
                box.width / 2 * c.width * f.width / long,
                box.height / 2 * c.height * f.height / long,
                -map.degrees,
              ],
              inverted: invert,
              values: values);
        case 'gradient':
          final from = _numbers(part['from'], 2, 'from'), to = _numbers(part['to'], 2, 'to');
          final (x, y) = map.toPhoto(from[0], from[1]);
          final (x2, y2) = map.toPhoto(to[0], to[1]);
          area = PhotoArea(id: e.nextArea, kind: AreaKind.linear, name: name,
              shape: [x, y, x2, y2], inverted: invert, values: values);
        default:
          throw ToolError('kind of a part must be "sky", "grass", "snow", '
              '"subject", "background", "circle" or "gradient" (got "$kind").');
      }
      e = e.withArea(area);
    }
    for (final v in spots) {
      final s = v as Map;
      final at = _numbers([s['x'], s['y']], 2, 'x and y of a spot');
      final wide = s['size'];
      if (wide != null && (wide is! num || !(wide > 0 && wide <= .2))) {
        throw ToolError('size of a spot must be above 0 and at most 0.2.');
      }
      final (x, y) = map.toPhoto(at[0], at[1]);
      final spot = PhotoSpot([x, y], size: ((wide as num?)?.toDouble() ?? .02) / 2, fill: s['rebuild'] == true);
      e = e.withSpots([...e.spots, spot]);
      if (!spot.fill) {
        final way = await desk.engine.cover(file, e.withLook(PhotoEngine.look), e.spots.length - 1);
        e = e.withSpots([...e.spots.take(e.spots.length - 1), spot.withFrom(way)]);
      }
    }
    for (final v in copies) {
      final c = v as Map;
      final box = PhotoDesk.onPhoto(e, size, _cropBox(c['box'], 'box of a copy'));
      final to = _numbers(c['to'], 2, 'to of a copy');
      final (x, y) = map.toPhoto(to[0], to[1]);
      // One stroke along the longer side, as wide as the shorter one.
      final long = math.max(size.width, size.height);
      final w = box.width * size.width, h = box.height * size.height;
      final r = math.min(w, h) / 2;
      if (r / long > .5) throw ToolError('The box of a copy is too large.');
      final dx = (w / 2 - r) / size.width, dy = (h / 2 - r) / size.height;
      final n = ((math.max(w, h) / 2 - r) / r * 3).ceil();
      e = e.withSpots([
        ...e.spots,
        PhotoSpot([
          // (dots close to each other)
          for (var i = -n; i <= n; i++) ...[
            box.centerX + (n == 0 ? 0 : dx * i / n),
            box.centerY + (n == 0 ? 0 : dy * i / n),
          ],
        ], size: r / long, soft: 30, copy: true, blend: c['blend'] == true)
            .movedBy(x - box.centerX, y - box.centerY),
      ]);
    }
    return e;
  }

  Future<ToolResult> _editPhotos(Map<String, dynamic> a, ToolCall call) =>
      _desk(write: true, f: (desk) async {
        final on = _photosOf(desk, a);
        const what = [
          'adjust', 'copy_from', 'crop_shape', 'crop_box', 'turn', 'angle', //
          'auto_level', 'parts', 'clear_parts', 'spots', 'copies',
          'clear_spots', 'edit_file', 'reset',
        ];
        if (!what.any((k) => a[k] != null && a[k] != false)) {
          throw ToolError('Nothing to do: give at least one of ${what.join(', ')}.');
        }
        final copy = _s(a, 'copy_from');
        final from = copy == null ? null : desk.photo(copy).edit;
        final pick = _s(a, 'edit_file');
        final notes = <String>[];
        final next = <String, PhotoMarks>{};
        for (final (i, d) in on.indexed) {
          if (call.isCancelled) throw ToolError('Stopped; nothing was changed.');
          call.progress(i.toDouble(), total: on.length.toDouble(), message: d.photo.title);
          var m = d.marks;
          if (pick != null) m = m.withEditPick(PhotoKind.values.byName(pick));
          final file = m.fileOf(d.photo);
          // Says so now when this kind of RAW cannot be edited.
          if (file.kind == PhotoKind.raw) {
            try {
              await desk.engine.rawFrame(file);
            } on PhotoEngineError catch (e) {
              notes.add('${d.photo.title} was left out: ${e.message}');
              continue;
            }
          }
          var e = a['reset'] == true ? PhotoEdit.none : d.edit;
          if (from != null) e = e.withLightOf(from);
          e = _adjusted(e, a['adjust']);
          if (a['clear_parts'] == true) {
            for (final x in e.areas) {
              e = e.withoutArea(x.id);
            }
          }
          if (a['clear_spots'] == true) e = e.withSpots(const []);
          // Places are told on the picture as it is shown now, so before
          // the crop changes.
          e = await _partsAndSpots(desk, d, file, e, a, notes);
          e = await _framed(desk, file, e, a, notes, d.photo.title);
          next[d.photo.id] = m.withEditOf(file.kind, e.withLook(PhotoEngine.look));
        }
        final done = [for (final d in on) if (next.containsKey(d.photo.id)) d];
        if (done.isEmpty) throw ToolError('Nothing was changed. ${notes.join('. ')}');
        final before = done.first.edit;
        final first = a['show'] == false
            ? null
            : await desk.picture(done.first, before, side: 900);
        final n = await desk.change(done, 'Edit by Claude', (d, _) => next[d.photo.id]!);
        final pictures = [
          if (first != null) ...[
            ('${done.first.photo.title}, before', first),
            ('${done.first.photo.title}, after',
                await desk.picture(done.first, done.first.edit, side: 900)),
          ],
        ];
        if (n > 0) await desk.save();
        return ToolResult(
            '${n == 0 ? 'Nothing changed: the edits were like this already.' : 'Edited ${_count(n)} as one step ("${desk.marker.undoName}"); undo_photo_change takes it back.'}'
            '${notes.isEmpty ? '' : '\nNOTE: ${notes.join('\n')}'}',
            pictures: pictures,
            structured: {
              'changed': n,
              'step': ?(n == 0 ? null : desk.marker.undoName),
              'photos': [for (final d in done.take(50)) _photoJson(desk, d)],
              if (notes.isNotEmpty) 'notes': notes,
            });
      });

  Future<PhotoEdit> _framed(PhotoDesk desk, PhotoFile file, PhotoEdit e,
      Map<String, dynamic> a, List<String> notes, String title) async {
    final box = a['crop_box'], shape = _s(a, 'crop_shape');
    if (box != null && shape != null) throw ToolError('Give crop_box or crop_shape, not both.');
    for (var t = (ClipForgeTools._i(a, 'turn') ?? 0) % 4; t > 0; t--) {
      e = e.turnedRight;
    }
    if (box == null && shape == null && a['angle'] == null && a['auto_level'] != true) return e;
    final size = await desk.frameOf(file);
    var angle = (a['angle'] as num?)?.toDouble();
    if (a['auto_level'] == true) {
      angle = await desk.engine.level(file, e);
      if (angle == null) notes.add('$title: nothing in it tells what is level');
    }
    if (angle != null) e = PhotoDesk.straightened(e, angle, size);
    final f = size.turnedBy(e.turns);
    if (shape == 'none') return e.withFrame(angle: e.angle, crop: e.angle == 0 ? null : f.largest(angle: e.angle));
    if (shape != null) {
      final s = shape == 'original' ? f.shape : () {
        final [w, h] = shape.split(':').map(double.parse).toList();
        return w / h;
      }();
      final c = e.fitted(size).crop ?? CropBox.all;
      final most = f.largest(shape: s);
      return e.withFrame(
          angle: e.angle,
          crop: f.shrunk(CropBox.centered(c.centerX, c.centerY, most.width, most.height), e.angle));
    }
    if (box != null) {
      final b = _cropBox(box, 'crop_box');
      final c = e.fitted(size).crop ?? CropBox.all;
      return e.withFrame(
          angle: e.angle,
          crop: f.shrunk(
              CropBox(c.left + b.left * c.width, c.top + b.top * c.height,
                  c.left + b.right * c.width, c.top + b.bottom * c.height),
              e.angle));
    }
    return e;
  }

  static String _count(int n) => n == 1 ? '1 photo' : '$n photos';

  Future<ToolResult> _markPhotos(Map<String, dynamic> a, ToolCall call) =>
      _desk(write: true, f: (desk) async {
        final on = _photosOf(desk, a, max: 2000);
        final marker = desk.marker;
        List<String> names(String key) =>
            [for (final v in a[key] as List? ?? const []) if ('$v'.trim().isNotEmpty) '$v'.trim()];
        Set<String> ids(String key, List<PhotoTag> tags, PhotoTag? Function(String)? make) => {
              for (final n in names(key))
                ?(tags.where((t) => t.name.toLowerCase() == n.toLowerCase()).firstOrNull ?? make?.call(n))?.id,
            };
        final moreLabels = ids('add_labels', marker.labels, marker.addLabel);
        final lessLabels = ids('remove_labels', marker.labels, null);
        final moreAlbums = ids('add_albums', marker.albums, marker.addAlbum);
        final lessAlbums = ids('remove_albums', marker.albums, null);
        final moreWords = names('add_keywords');
        final lessWords = {for (final w in names('remove_keywords')) w.toLowerCase()};
        final stars = ClipForgeTools._i(a, 'stars'), color = _s(a, 'color'), rejected = a['rejected'] as bool?;
        if ((a.keys.toSet()..remove('paths')).isEmpty) {
          throw ToolError('Nothing to do: say which marks to change.');
        }
        final n = await desk.change(on, 'Marks by Claude', (_, m) {
          if (stars != null) m = m.withStars(stars);
          if (color != null) m = m.withColor(color == 'none' ? null : PhotoColor.values.byName(color));
          if (rejected != null) m = m.withRejected(rejected);
          return m
              .withLabels({...m.labels, ...moreLabels}.difference(lessLabels))
              .withAlbums({...m.albums, ...moreAlbums}.difference(lessAlbums))
              .withKeywords({
                for (final w in {...m.keywords, ...moreWords})
                  if (!lessWords.contains(w.toLowerCase())) w,
              });
        });
        if (n > 0) await desk.save();
        return ToolResult(
            n == 0
                ? 'Nothing changed: the marks were like this already.'
                : 'Marked ${_count(n)}; undo_photo_change takes it back.',
            structured: {
              'changed': n,
              'step': ?(n == 0 ? null : marker.undoName),
              'photos': [for (final d in on.take(50)) _photoJson(desk, d)],
            });
      });

  Future<ToolResult> _undoPhotoChange(Map<String, dynamic> a, ToolCall call) =>
      _desk(write: true, f: (desk) async {
        final redo = a['redo'] == true;
        final marker = desk.marker;
        final name = redo ? marker.redoName : marker.undoName;
        if (name == null) throw ToolError('There is nothing to ${redo ? 'redo' : 'undo'}.');
        final expected = _s(a, 'expected');
        if (expected != null && expected != name) {
          throw ToolError('The last step is "$name", not "$expected"; nothing '
              'was changed. Ask the user before taking back something they did.');
        }
        final n = (redo ? marker.redo() : marker.undo()).length;
        await desk.save();
        return ToolResult('${redo ? 'Redone' : 'Undone'}: "$name" ($n photos).',
            structured: {'step': name, 'photos_changed': n, 'next': ?marker.undoName});
      });

  Future<ToolResult> _savePhotos(Map<String, dynamic> a, ToolCall call) =>
      _desk(write: false, f: (desk) async {
        final on = _photosOf(desk, a);
        final project = _s(a, 'project_id');
        final loaded = project == null ? null : await _load(project);
        if (loaded != null) {
          await _requireClosedInApp(loaded.dir, loaded.project.name);
        }
        final to = _s(a, 'to_folder') ??
            (loaded == null ? null : p.join(loaded.dir, 'photos'));
        if (to == null) throw ToolError('Give to_folder (or project_id).');
        if (!p.isAbsolute(to)) throw ToolError('to_folder must be a full path.');
        if (_s(a, 'to_folder') != null &&
            (desk.folderFor(to) != null ||
                isAmongOriginals(to, [for (final d in on) ...d.photo.files]))) {
          throw ToolError('"$to" is a folder with original photos. Choose '
              'another one, so that new files do not mix with them.');
        }
        final hdr = a['hdr'] == true;
        final photos = [for (final d in on) d.photo];
        if (hdr && (on.length < 2 || on.length > PhotoEngine.mostTogether)) {
          throw ToolError('hdr needs 2 to ${PhotoEngine.mostTogether} photos of the same scene.');
        }
        Directory(to).createSync(recursive: true);
        Future<SavedPhotos> save(List<PhotoToSave> what) => savePhotos(
          desk.engine,
          what,
          to,
          _s(a, 'size') == 'full' ? (loaded == null ? PhotoSize.full : PhotoSize.video) : PhotoSize.social,
          onProgress: (done, name) =>
              call.progress(done.toDouble(), total: what.length.toDouble(), message: name),
          stop: () => call.isCancelled,
        );
        final raw = allHave(photos, PhotoKind.raw);
        var result = await save(hdr
            ? [hdrOf(photos, hdrStart(), raw: raw)]
            : [for (final d in on) PhotoToSave(d.file, d.edit)]);
        if (hdr && raw && result.failed.isNotEmpty && allHave(photos, PhotoKind.jpeg)) {
          result = await save([hdrOf(photos, hdrStart(), raw: false)]);
        }
        if (loaded != null && _s(a, 'to_folder') == null) {
          await notePhotoSources(to, result);
        }
        final text = [
          'Saved ${_count(result.saved.length)} in $to:',
          for (final f in result.saved) '- ${p.basename(f)}',
          for (final (name, why) in result.failed) 'NOT saved: $name ($why)',
          if (result.stopped) 'Stopped before the end.',
        ];
        Map<String, dynamic>? added;
        if (loaded != null && result.saved.isNotEmpty) {
          final r = await _addMedia({
            'project_id': project,
            'paths': result.saved,
            'photo_duration_ms': ?ClipForgeTools._i(a, 'photo_duration_ms'),
          }, call);
          text.add(r.text);
          added = r.structured;
        }
        return ToolResult(text.join('\n'),
            isError: result.saved.isEmpty,
            structured: {
              'saved': result.saved,
              if (result.failed.isNotEmpty)
                'failed': [for (final (n, w) in result.failed) {'photo': n, 'why': w}],
              'project': ?added?['project'],
            });
      });
}

/// Loads the photo engine: inside the app's own test runs it is part of the
/// program, for the installed helper it is a file next to it.
bool findPhotoEngine() {
  if (_engineFound) return true;
  final name = photoEngineName(Platform.operatingSystem);
  final file = File(Platform.environment['CLIPFORGE_PHOTO_ENGINE'] ??
      p.join(p.dirname(Platform.resolvedExecutable), name));
  try {
    if (file.existsSync()) PhotoEngine.useLibrary(file.path);
  } catch (_) {
    // Of another ClipForge, or damaged: the same as not there.
  }
  return _engineFound = PhotoEngine.available;
}

bool _engineFound = false;
