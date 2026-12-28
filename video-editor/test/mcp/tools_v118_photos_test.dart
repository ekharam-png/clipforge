// 1.18 in the Claude tools: the photos (list_photos, look_at_photos,
// edit_photos, mark_photos, undo_photo_change, save_photos). They change
// the same marks as the Photos page, never a photo, only in folders the
// user opened, and not while that page is open.

import 'dart:io';

import 'package:clipforge/core/photos/photo_area.dart';
import 'package:clipforge/core/photos/photo_edit.dart';
import 'package:clipforge/core/photos/photo_library.dart';
import 'package:clipforge/core/photos/photo_marker.dart';
import 'package:clipforge/core/photos/photo_store.dart';
import 'package:clipforge/core/storage/project_lock.dart';
import 'package:clipforge/media/photos/photo_info.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../photos/photo_support.dart';
import 'support.dart';

void main() {
  late Bench b;
  late Client c;
  late String shoot, data;
  late Map<String, String> seal;

  String photo(int n, [String ending = 'JPG']) =>
      p.join(shoot, 'DSC_${'$n'.padLeft(4, '0')}.$ending');
  Future<PhotoMarker> library() async =>
      PhotoMarker((await PhotoStore(data).load()).data);
  Future<PhotoMarks> marks(int n) async => (await library())
      .records
      .firstWhere((r) => r.key == p.basenameWithoutExtension(photo(n)).toLowerCase())
      .marks;
  (int, int) sizeOf(List<int> jpeg) {
    final i = readPhotoInfo(
        put(b.tmp.path, 'answer.jpg', jpeg).path, PhotoKind.jpeg);
    return (i.width, i.height);
  }

  setUp(() async {
    b = Bench();
    c = b.client;
    shoot = p.join(b.tmp.path, 'shoot');
    data = p.join(b.tmp.path, 'ClipForge', 'photos');
    putPairs(shoot, 3);
    seal = sealOf(shoot);
    // What opening the folder on the Photos page leaves.
    final store = PhotoStore(data);
    final m = PhotoMarker((await store.load()).data)
      ..openedFolder(PhotoFolder(shoot));
    await store.save(m.data);
  });
  tearDown(() {
    expect(sealOf(shoot), seal, reason: 'the originals never change');
    b.dispose();
  });

  test('list: the folders, then the photos with what is on them', () async {
    var r = await c.ok('list_photos');
    expect(r.text, contains(shoot));
    await c.ok('mark_photos', {
      'paths': [photo(1), photo(2, 'NEF')],
      'stars': 4,
      'color': 'green',
      'add_labels': ['Print'],
      'add_keywords': ['lake'],
    });
    r = await c.ok('list_photos', {'folder': shoot});
    expect(r.data['in_folder'], 3);
    final first = (r.data['photos'] as List).first as Map;
    expect(first['path'], photo(1));
    expect(first['raw_path'], photo(1, 'NEF'));
    expect(first['labels'], ['Print']);
    r = await c.ok('list_photos', {'folder': shoot, 'label': 'print', 'min_stars': 3});
    expect(r.data['matching'], 2);
    expect(await c.fails('list_photos', {'folder': shoot, 'label': 'nope'}),
        allOf(contains('There are: '), contains('Print')));
    // A rejected photo is only marked.
    await c.ok('mark_photos', {'paths': [photo(3)], 'rejected': true});
    r = await c.ok('list_photos', {'folder': shoot});
    expect(r.data['matching'], 2);
  });

  test('look: small copies, before and after', () async {
    var r = await c.ok('look_at_photos', {'paths': [photo(1)]});
    expect(r.pictures.single.$1, 'DSC_0001');
    expect(sizeOf(r.pictures.single.$2), (1024, 683));
    await c.ok('edit_photos', {'paths': [photo(1)], 'adjust': {'exposure': 1}});
    r = await c.ok('look_at_photos', {'paths': [photo(1)], 'before': true, 'side': 300});
    expect([for (final x in r.pictures) x.$1], ['DSC_0001, before', 'DSC_0001, after']);
    expect(r.pictures[0].$2, isNot(r.pictures[1].$2));
    expect(await c.fails('look_at_photos', {'paths': [for (var i = 0; i < 7; i++) p.join(shoot, 'x$i.jpg')]}),
        contains('There is no photo'));
  });

  test('edit several as one step, see the first, undo and redo', () async {
    final r = await c.ok('edit_photos', {
      'paths': [photo(1), photo(2)],
      'adjust': {'shadows': 30, 'saturation': 10, 'clarity': -15},
      'crop_shape': '4:5',
    });
    expect(r.pictures.length, 2);
    final (w, h) = sizeOf(r.pictures.last.$2);
    expect(w / h, closeTo(.8, .01));
    final edit = (await marks(2)).edit;
    expect(edit.value(PhotoAdjust.clarity), -15);
    expect(edit.look, greaterThan(0));
    final step = r.data['step'] as String;
    expect(await c.fails('undo_photo_change', {'expected': 'Stars'}), contains(step));
    await c.ok('undo_photo_change', {'expected': step});
    expect((await marks(1)).edit.isNone, isTrue);
    await c.ok('undo_photo_change', {'redo': true});
    expect((await marks(2)).edit, edit);
    // Sliders left out stay; a second crop goes by the picture as shown.
    await c.ok('edit_photos', {
      'paths': [photo(1)], 'adjust': {'shadows': 5}, 'crop_box': [0, 0, .5, .5], 'show': false,
    });
    final next = (await marks(1)).edit;
    expect(next.value(PhotoAdjust.shadows), 5);
    expect(next.value(PhotoAdjust.saturation), 10);
    expect(next.crop!.width, closeTo(edit.crop!.width / 2, .001));
    expect(next.crop!.left, closeTo(edit.crop!.left, .001));
    // Light and color of another photo, without its crop.
    await c.ok('edit_photos', {'paths': [photo(3)], 'copy_from': photo(1)});
    expect((await marks(3)).edit.value(PhotoAdjust.shadows), 5);
    expect((await marks(3)).edit.crop, isNull);
    await c.ok('edit_photos', {'paths': [photo(3)], 'reset': true});
    expect((await marks(3)).edit.isNone, isTrue);
  });

  test('the edited file of a pair is gone: the other one is not edited, and '
      'Claude is told', () async {
    await c.ok('edit_photos', {
      'paths': [photo(1)], 'adjust': {'shadows': 30}, 'show': false,
    });
    final raw = p.setExtension(photo(1), '.NEF');
    expect(File(raw).existsSync(), isTrue);
    // (Taken away by the user, and put back at the end.)
    File(photo(1)).renameSync('${photo(1)}.away');
    final r = await c.ok('list_photos', {'folder': p.dirname(raw)});
    File('${photo(1)}.away').renameSync(photo(1));
    final it = (r.data['photos'] as List)
        .cast<Map>()
        .singleWhere((f) => f['path'] == raw);
    expect(it['edit'], isNull);
    expect(it['note'], contains('edited as JPEG'));
  });

  test('parts and spots land where they were pointed at, also on a turned '
      'and cropped photo', () async {
    await c.ok('edit_photos', {
      'paths': [photo(1)], 'turn': 1, 'crop_box': [.2, .1, .8, .7], 'show': false,
    });
    await c.ok('edit_photos', {
      'paths': [photo(1)],
      'parts': [
        {'kind': 'circle', 'box': [.4, .3, .6, .7], 'adjust': {'exposure': 1}},
        {'kind': 'gradient', 'from': [.5, 0], 'to': [.5, .5], 'adjust': {'exposure': -1}},
      ],
      'spots': [{'x': .25, 'y': .75}],
      'copies': [{'box': [.1, .1, .3, .2], 'to': [.7, .8], 'blend': true}],
    });
    final e = (await marks(1)).edit;
    final map = PhotoMap(e, const PhotoFrame(2400, 1600));
    final circle = e.areas.first;
    final (cx, cy) = map.toShown(circle.shape[0], circle.shape[1]);
    expect(cx, closeTo(.5, .001));
    expect(cy, closeTo(.5, .001));
    // 0.1 of the shown width across, 0.2 of its height down.
    expect(circle.shape[2] * map.long, closeTo(.1, .001));
    final copy = e.spots.last, k = copy.points.length ~/ 2 ~/ 2 * 2;
    final (tx, ty) = map.toShown(copy.points[k], copy.points[k + 1]);
    expect([tx, ty], [closeTo(.7, .001), closeTo(.8, .001)]);
    final (fx, fy) = map.toShown(copy.points[k] + copy.from!.$1, copy.points[k + 1] + copy.from!.$2);
    expect([fx, fy], [closeTo(.2, .001), closeTo(.15, .001)]);
    expect(copy.copy && copy.blend, isTrue);
    final spot = e.spots.first;
    expect(spot.size, .01);
    final (sx, sy) = map.toShown(spot.points[0], spot.points[1]);
    expect(sx, closeTo(.25, .001));
    expect(sy, closeTo(.75, .001));
    expect(e.areas.last.kind, AreaKind.linear);
    final r = await c.ok('edit_photos', {'paths': [photo(1)], 'clear_parts': true, 'clear_spots': true});
    expect(((r.data['photos'] as List).single as Map)['edit'], isNot(contains('parts')));
  });

  test('nothing is done outside the folders the user opened, or with the '
      'Photos page open', () async {
    final other = put(p.join(b.tmp.path, 'private'), 'a.jpg', jpegPhoto('x')).path;
    for (final tool in ['look_at_photos', 'edit_photos', 'save_photos', 'mark_photos']) {
      expect(await c.fails(tool, {'paths': [other], if (tool == 'edit_photos') 'turn': 1}),
          contains('not in a folder that was opened'), reason: tool);
    }
    expect(await c.fails('look_at_photos', {'paths': [p.join(shoot, '..', 'private', 'a.jpg')]}),
        contains('not in a folder that was opened'));
    final page = AppProjectLock(data, app: 'test')..acquire();
    try {
      expect(await c.fails('edit_photos', {'paths': [photo(1)], 'turn': 1}),
          contains('The Photos page is open'));
      await c.ok('look_at_photos', {'paths': [photo(1)]});
    } finally {
      page.release();
    }
    await c.ok('edit_photos', {'paths': [photo(1)], 'turn': 1});
    expect((await checkProjectLock(data)).isHeld, isFalse);
  });

  test('wrong sliders and places are explained and change nothing', () async {
    for (final (a, says) in [
      ({'adjust': {'brightness': 5}}, 'There is no slider "brightness"'),
      ({'adjust': {'blur': 5}}, 'only on a part'),
      ({'adjust': {'exposure': 50}}, 'from -5 to 5'),
      ({'crop_box': [0, 0, 2, 1]}, 'from 0 to 1'),
      ({'copies': [{'box': [.1, .1, .3, .2]}]}, 'to of a copy'),
      ({'parts': [{'kind': 'subject', 'adjust': {'blur': 5}}]}, 'box of a subject'),
      (<String, Object>{}, 'Nothing to do'),
    ]) {
      expect(await c.fails('edit_photos', {'paths': [photo(1)], ...a}), contains(says));
    }
    // The made-up NEF holds no RAW data: said, and the photo left out.
    expect(await c.fails('edit_photos', {'paths': [photo(1)], 'edit_file': 'raw', 'turn': 1}),
        contains('was left out'));
    expect((await library()).canUndo, isFalse);
  });

  test('save: new files, never among the originals; into a video', () async {
    await c.ok('edit_photos', {'paths': [photo(1)], 'crop_shape': '1:1'});
    expect(await c.fails('save_photos', {'paths': [photo(1)], 'to_folder': shoot}),
        contains('original photos'));
    final to = p.join(b.tmp.path, 'out');
    for (var i = 0; i < 2; i++) {
      await c.ok('save_photos', {'paths': [photo(1)], 'to_folder': to});
    }
    expect(Directory(to).listSync().map((f) => p.basename(f.path)).toSet(),
        {'DSC_0001-social.jpg', 'DSC_0001-social (2).jpg'});
    await c.ok('save_photos', {
      'paths': [photo(1), photo(2)], 'to_folder': to, 'size': 'full', 'hdr': true,
    });
    expect(File(p.join(to, 'DSC_0001-HDR.jpg')).existsSync(), isTrue);
    expect(await c.fails('save_photos', {'paths': [photo(1)], 'to_folder': to, 'hdr': true}),
        contains('2 to 9'));
    await b.seed('film', name: 'Film', clips: [b.video('a')]);
    final r = await c.ok('save_photos', {
      'paths': [photo(1), photo(2)], 'project_id': 'Film', 'size': 'full', 'photo_duration_ms': 4000,
    });
    expect(r.text, contains('Added 2 clip(s)'));
    final film = await b.store.load('film');
    expect(film.clips.length, 3);
    expect(film.clips[1].path, p.join(b.store.rootPath, 'film', 'photos', 'DSC_0001-video.jpg'));
    expect((film.clips[1].width, film.clips[1].height), (1600, 1600));
    expect(film.clips[2].outMs, 4000);
  }, skip: skipWithoutFfmpeg);

  test('a video clip gets the light and color of an edited photo', () async {
    await b.seed('film', name: 'Film', clips: [b.video('a')]);
    expect(await c.fails('set_clip_properties', {
      'project_id': 'film', 'clip_id': 'a', 'look_from_photo': photo(1),
    }), contains('no edits of light and color'));
    await c.ok('edit_photos', {'paths': [photo(1)], 'adjust': {'saturation': -100}});
    await c.ok('set_clip_properties', {
      'project_id': 'film', 'clip_id': 'a', 'look_from_photo': photo(1),
    });
    expect((await b.store.load('film')).clips.single.saturation, lessThan(-.9));

    // Given to all: a photo that has its edits already stays as it is.
    const copy = '/d/1b4e28ba-2fa1-41d2-883f-0016d3cca427/photos/beach.jpg';
    await b.seed('mix', name: 'Mix', clips: [
      b.video('a'),
      b.photo('e').copyWith(path: copy),
    ]);
    final r = await c.ok('set_clip_properties', {
      'project_id': 'mix', 'clip_id': 'all', 'look_from_photo': photo(1),
    });
    expect(r.text, contains('keep their own look'));
    final mix = (await b.store.load('mix')).clips;
    expect(mix.first.saturation, lessThan(-.9));
    expect(mix.last.saturation, 0);
  });

  test('without the Photos page used before: said', () async {
    Directory(data).deleteSync(recursive: true);
    expect(await c.fails('list_photos'), contains('Nobody has used the Photos page'));
  });
}
