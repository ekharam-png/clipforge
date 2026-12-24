// Photos, phase 1: pairs, marks, undo, saving, matching and filters.

import 'dart:convert';
import 'dart:io';

import 'package:clipforge/core/photos/photo_filter.dart';
import 'package:clipforge/core/photos/photo_library.dart';
import 'package:clipforge/core/photos/photo_marker.dart';
import 'package:clipforge/core/photos/photo_match.dart';
import 'package:clipforge/core/photos/photo_scan.dart';
import 'package:clipforge/core/photos/photo_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'photo_support.dart';

void main() {
  late Directory tmp;
  late String shoot;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('cf photos ');
    shoot = p.join(tmp.path, 'shoot');
    Directory(shoot).createSync();
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  PhotoMarker fresh() => PhotoMarker(PhotoLibraryData.fresh());
  PhotoStore store() => PhotoStore(p.join(tmp.path, 'data'));

  group('pairs', () {
    List<String> scan({bool subfolders = false}) => [
          for (final f in scanPhotos(shoot, subfolders: subfolders).photos)
            '${p.relative(f.dir, from: shoot)}/${f.title}:'
                '${f.raw == null ? '' : 'R'}${f.jpeg == null ? '' : 'J'}',
        ];

    test('RAW with JPEG, RAW alone, JPEG alone, any case of the ending', () {
      for (final n in [
        'DSC_0001.NEF', 'DSC_0001.JPG', 'DSC_0002.nef', 'DSC_0002.jpg', //
        'DSC_0003.Nef', 'DSC_0003.jpeg', 'DSC_0004.NEF', 'DSC_0005.JPEG',
        'notes.txt', 'DSC_0006.MOV', '._DSC_0001.NEF', 'DSC_0007.png',
      ]) {
        put(shoot, n, [1, 2, 3]);
      }
      expect(scan(), [
        './DSC_0001:RJ', './DSC_0002:RJ', './DSC_0003:RJ', //
        './DSC_0004:R', './DSC_0005:J',
      ]);
    });

    test('names that differ in case only belong together', () {
      put(shoot, 'dsc_0001.nef', [1]);
      put(shoot, 'DSC_0001.JPG', [1]);
      expect(scan(), ['./DSC_0001:RJ']);
    });

    test('spaces, Cyrillic and Hebrew letters', () {
      for (final n in [
        'my photo 1.NEF', 'my photo 1.JPG', 'Свадьба Йод 2.NEF', //
        'Свадьба Йод 2.jpg', 'חתונה 3.NEF', 'חתונה 3.JPG', 'a.b.c.NEF', 'a.b.c.JPG',
      ]) {
        put(shoot, n, [1]);
      }
      expect(scan().toSet(), {
        './my photo 1:RJ', './Свадьба Йод 2:RJ', './חתונה 3:RJ', './a.b.c:RJ', //
      });
    });

    test('the same name in two folders is two photos; subfolders only when '
        'asked', () {
      put(shoot, 'DSC_0001.NEF', [1]);
      put(shoot, 'DSC_0001.JPG', [1]);
      put(p.join(shoot, 'second card'), 'DSC_0001.JPG', [1]);
      expect(scan(), ['./DSC_0001:RJ']);
      expect(scan(subfolders: true),
          ['./DSC_0001:RJ', 'second card/DSC_0001:J']);
      final ids = scanPhotos(shoot, subfolders: true).photos.map((f) => f.id);
      expect(ids.toSet(), hasLength(2));
    });

    test('A.jpg and A.jpeg are two photos, and no file is lost', () {
      put(shoot, 'A.jpg', [1]);
      put(shoot, 'A.jpeg', [1]);
      put(shoot, 'A.NEF', [1]);
      final photos = scanPhotos(shoot).photos;
      expect(photos, hasLength(2));
      expect(photos.expand((f) => f.files), hasLength(3));
      expect({for (final f in photos) f.key}, hasLength(2));
    });

    test('sorted the way people count', () {
      for (final n in ['p10.jpg', 'p2.jpg', 'P1.jpg']) {
        put(shoot, n, [1]);
      }
      expect(scan(), ['./P1:J', './p2:J', './p10:J']);
    });

    test('a folder that is not there says so', () {
      expect(() => scanPhotos(p.join(shoot, 'gone')),
          throwsA(isA<FileSystemException>()));
    });
  });

  group('marks', () {
    test('many photos at once are one undo step; undo and redo', () {
      putPairs(shoot, 3);
      final m = fresh();
      final ids = [for (final f in scanPhotos(shoot).photos) m.ensureRecord(f)];
      expect(m.change(ids, '4 stars', (x) => x.withStars(4)), 3);
      expect(m.change(ids.take(1), 'reject', (x) => x.withRejected(true)), 1);
      expect(m.change(ids, 'again', (x) => x.withStars(4)), 0,
          reason: 'nothing changed: no step');
      expect(m.undoName, 'reject');
      m.undo();
      expect(m.record(ids[0])!.marks, stars(4));
      m.undo();
      expect(m.records.every((r) => r.marks.isEmpty), isTrue);
      expect(m.canUndo, isFalse);
      m.redo();
      m.redo();
      expect(m.record(ids[0])!.marks,
          const PhotoMarks(stars: 4, rejected: true));
      expect(m.canRedo, isFalse);
    });

    test('labels and albums: add, rename, remove, each can be undone', () {
      putPairs(shoot, 1);
      final m = fresh();
      expect([for (final l in m.labels) l.name],
          ['Facebook', 'Print', 'Check again']);
      final id = m.ensureRecord(scanPhotos(shoot).photos.single);
      final a = m.addAlbum('Best  of 2026 ')!, b = m.addAlbum('Family')!;
      expect(a.name, 'Best of 2026');
      expect(m.addAlbum('family')!.id, b.id, reason: 'already there');
      m.change([id], 'albums', (x) => x.withAlbums({a.id, b.id}));
      expect(m.renameTag(b.id, 'best of 2026', album: true), isFalse);
      expect(m.renameTag(b.id, 'Семья', album: true), isTrue);
      m.removeTag(a.id, album: true);
      expect(m.record(id)!.marks.albums, {b.id});
      m.undo();
      expect(m.record(id)!.marks.albums, {a.id, b.id});
      expect(m.albums, hasLength(2));
      m.undo();
      expect(m.albums.last.name, 'Family');
    });

    test('the undo steps have a limit, the newest always stays', () {
      putPairs(shoot, 1);
      final m = fresh();
      final id = m.ensureRecord(scanPhotos(shoot).photos.single);
      for (var i = 1; i <= kPhotoUndoSteps + 20; i++) {
        m.change([id], 's$i', (x) => x.withStars(i.isEven ? 1 : 2));
      }
      expect(m.data.undo, hasLength(kPhotoUndoSteps));
      expect(m.undoName, 's${kPhotoUndoSteps + 20}');
    });
  });

  group('saving', () {
    test('everything returns after a restart, and undo still works', () async {
      putPairs(shoot, 2);
      final m = fresh();
      final saver = PhotoSaver(m, store());
      final photos = scanPhotos(shoot).photos;
      final id = m.ensureRecord(photos.first);
      final album = m.addAlbum('Выбор אלבום')!;
      m.change([id], 'all', (_) => PhotoMarks(
          stars: 5, color: PhotoColor.purple, rejected: true,
          labels: {m.labels.first.id}, albums: {album.id},
          keywords: const {'море', 'sea'}, editPick: PhotoKind.raw));
      m.change([id], 'less', (x) => x.withStars(1));
      m.openedFolder(PhotoFolder(shoot, subfolders: true));
      await saver.flush();
      expect(saver.lastError, isNull);
      saver.dispose();

      final loaded = await store().load();
      expect((loaded.recovered, loaded.damagedFile), (false, null));
      final again = PhotoMarker(loaded.data);
      expect(again.record(id)!.marks, m.record(id)!.marks);
      expect(again.record(id)!.files, m.record(id)!.files);
      expect(again.folders.single.path, shoot);
      expect(again.folders.single.subfolders, isTrue);
      expect(again.albums.single.name, 'Выбор אלבום');
      again.undo();
      expect(again.record(id)!.marks.stars, 5);
      again.redo();
      expect(again.record(id)!.marks.stars, 1);
      final json = jsonDecode(store().file.readAsStringSync()) as Map;
      expect(json['photoSchemaVersion'], kPhotoSchemaVersion);
    });

    test('the saver writes by itself a moment after the last change',
        () async {
      final m = fresh();
      final saver =
          PhotoSaver(m, store(), debounce: const Duration(milliseconds: 20));
      m.addAlbum('One');
      m.addAlbum('Two');
      expect(saver.hasPendingChanges, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(saver.hasPendingChanges, isFalse);
      expect((await store().load()).data.albums, hasLength(2));
      saver.dispose();
    });

    test('a damaged file is put aside and the one before it is used',
        () async {
      final m = fresh();
      m.addAlbum('Good');
      await store().save(m.data);
      final second = store(); // Another run of the app: keeps the last one.
      await second.load();
      m.addAlbum('Newer');
      await second.save(m.data);
      final text = second.file.readAsStringSync();
      second.file.writeAsStringSync(text.substring(0, text.length ~/ 2));
      final third = store();
      final loaded = await third.load();
      expect(loaded.recovered, isTrue);
      expect(loaded.data.albums.single.name, 'Good');
      expect(File(loaded.damagedFile!).existsSync(), isTrue);
      await third.save(loaded.data);
      expect((await store().load()).data.albums.single.name, 'Good');
    });

    test('a file of a newer ClipForge is not opened and not changed',
        () async {
      Directory(store().dir).createSync();
      const text = '{"photoSchemaVersion": 99, "photos": []}';
      store().file.writeAsStringSync(text);
      await expectLater(store().load(), throwsA(isA<PhotoLibraryTooNew>()));
      expect(store().file.readAsStringSync(), text);
    });

    test('a save that cannot work says so and is tried again', () async {
      File(p.join(tmp.path, 'data')).writeAsStringSync('in the way');
      final m = fresh()..addAlbum('A');
      final saver = PhotoSaver(m, store());
      m.addAlbum('B');
      await saver.flush();
      expect(saver.lastError, isNotNull);
      File(p.join(tmp.path, 'data')).deleteSync();
      await saver.flush();
      expect(saver.lastError, isNull);
      expect((await store().load()).data.albums, hasLength(2));
      saver.dispose();
    });
  });

  group('finding the marks again', () {
    late PhotoMarker m;
    late Map<String, String> byTitle;
    void mark(List<Photo> photos) {
      m = fresh();
      byTitle = {};
      for (final (i, f) in photos.indexed) {
        final id = m.ensureRecord(f);
        byTitle[f.title] = id;
        m.change([id], 's', (x) => x.withStars(i % 5 + 1));
      }
    }

    test('unchanged files are known without reading them', () {
      putPairs(shoot, 3);
      mark(scanPhotos(shoot).photos);
      final found = matchPhotos(scanPhotos(shoot).photos, m.records);
      expect(found.of, hasLength(3));
      expect(found.unsure, isEmpty);
    });

    test('a moved and renamed folder: matched by content', () {
      putPairs(shoot, 4);
      put(p.join(shoot, 'sub'), 'DSC_0001.JPG', jpegPhoto('sub'));
      mark(scanAndRead(shoot, subfolders: true));
      final there = p.join(tmp.path, 'Отпуск חופשה');
      Directory(shoot).renameSync(there);
      final now = scanAndRead(there, subfolders: true);
      expect(matchPhotos(now, m.records).of, isEmpty,
          reason: 'not before the user says where it is');
      final found = matchPhotos(now, m.records, moved: true);
      expect(found.of, hasLength(5));
      m.place({for (final f in now) found.of[f.id]!: f});
      expect(matchPhotos(scanPhotos(there, subfolders: true).photos, m.records).of,
          found.of);
    });

    test('photos renamed inside the folder are found by content', () {
      putPairs(shoot, 2);
      mark(scanAndRead(shoot));
      for (final e in ['NEF', 'JPG']) {
        File(p.join(shoot, 'DSC_0001.$e')).renameSync(p.join(shoot, 'Anna.$e'));
      }
      final before = matchPhotos(scanPhotos(shoot).photos, m.records);
      expect(before.of, hasLength(1));
      expect(before.unsure, hasLength(1), reason: 'it must be read first');
      final now = scanAndRead(shoot);
      final found = matchPhotos(now, m.records);
      expect(found.of[now.singleWhere((f) => f.title == 'Anna').id],
          byTitle['DSC_0001']);
      expect(found.unsure, isEmpty);
    });

    test('another shoot under the same names gets NO marks', () {
      putPairs(shoot, 3);
      mark(scanAndRead(shoot));
      Directory(shoot).deleteSync(recursive: true);
      for (var i = 1; i <= 3; i++) {
        put(shoot, 'DSC_000$i.JPG', jpegPhoto('a different day $i'));
        put(shoot, 'DSC_000$i.NEF', nefPhoto('a different day $i'));
      }
      expect(matchPhotos(scanPhotos(shoot).photos, m.records).of, isEmpty);
      expect(matchPhotos(scanAndRead(shoot), m.records).of, isEmpty);
    });

    test('a JPEG saved again by another program keeps its marks', () {
      const taken = '2026:12:20 10:11:12';
      put(shoot, 'a.jpg', jpegPhoto('first', taken: taken));
      mark(scanAndRead(shoot));
      put(shoot, 'a.jpg', jpegPhoto('edited elsewhere', taken: taken));
      expect(matchPhotos(scanAndRead(shoot), m.records).of, hasLength(1));
    });

    test('one half of a pair is enough; the other is remembered', () {
      putPairs(shoot, 1);
      mark(scanAndRead(shoot));
      File(p.join(shoot, 'DSC_0001.NEF')).deleteSync();
      final now = scanAndRead(shoot);
      final found = matchPhotos(now, m.records);
      expect(found.of, hasLength(1));
      m.place({found.of.values.single: now.single});
      expect(m.records.single.files.keys.toSet(), PhotoKind.values.toSet());
    });

    test('equal copies are told apart by name, and never by guess', () {
      final same = jpegPhoto('the same');
      for (final n in ['a', 'b', 'c']) {
        put(shoot, '$n.jpg', same);
      }
      mark(scanAndRead(shoot));
      final there = p.join(tmp.path, 'there');
      Directory(shoot).renameSync(there);
      var now = scanAndRead(there);
      var found = matchPhotos(now, m.records, moved: true);
      for (final f in now) {
        expect(found.of[f.id], byTitle[f.title]);
      }
      for (final n in ['a', 'b', 'c']) {
        File(p.join(there, '$n.jpg')).renameSync(p.join(there, 'x$n.jpg'));
      }
      now = scanAndRead(there);
      found = matchPhotos(now, m.records, moved: true);
      expect(found.of, isEmpty);
    });
  });

  test('filters: stars, color, label, keyword, album, rejected, files', () {
    final file = PhotoFile(
        path: 'a.nef', kind: PhotoKind.raw, size: 1, modifiedMs: 1);
    final jpeg = PhotoFile(
        path: 'a.jpg', kind: PhotoKind.jpeg, size: 1, modifiedMs: 1);
    final pair = Photo(dir: '', key: 'a', raw: file, jpeg: jpeg);
    final raw = Photo(dir: '', key: 'a', raw: file);
    const marks = PhotoMarks(stars: 3, color: PhotoColor.red, labels: {'l1'},
        albums: {'a1', 'a2'}, keywords: {'sea'});
    const f = PhotoFilter();
    expect(f.isEmpty, isTrue);
    expect(f.matches(raw, PhotoMarks.none), isTrue);
    for (final (filter, yes) in [
      (f.copyWith(minStars: 3), true),
      (f.copyWith(minStars: 4), false),
      (f.copyWith(unrated: true), false),
      (f.copyWith(colors: {PhotoColor.red, PhotoColor.blue}), true),
      (f.copyWith(colors: {PhotoColor.blue}), false),
      (f.copyWith(labels: {'l1'}), true),
      (f.copyWith(labels: {'l2'}), false),
      (f.copyWith(keywords: {'sea'}), true),
      (f.copyWith(keywords: {'land'}), false),
      (f.copyWith(albums: {'a2'}), true),
      (f.copyWith(albums: {'a3'}), false),
      (f.copyWith(rejected: RejectFilter.hide), true),
      (f.copyWith(rejected: RejectFilter.only), false),
      (f.copyWith(files: {PhotoFiles.rawAndJpeg}), true),
      (f.copyWith(files: {PhotoFiles.rawOnly}), false),
      (f.copyWith(minStars: 3, colors: {PhotoColor.blue}), false),
    ]) {
      expect(filter.isEmpty, isFalse);
      expect(filter.matches(pair, marks), yes);
    }
    expect(f.copyWith(files: {PhotoFiles.rawOnly}).matches(raw, marks), isTrue);
    expect(
        f.copyWith(rejected: RejectFilter.hide)
            .matches(raw, marks.withRejected(true)),
        isFalse);
  });
}
