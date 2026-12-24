// Photos, phase 1: reading JPEG and NEF files, broken ones, the reader's
// isolates and the cache of small pictures.

import 'dart:io';
import 'dart:typed_data';

import 'package:clipforge/core/photos/photo_library.dart';
import 'package:clipforge/core/photos/photo_scan.dart';
import 'package:clipforge/media/photos/photo_cache.dart';
import 'package:clipforge/media/photos/photo_info.dart';
import 'package:clipforge/media/photos/photo_reader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'photo_support.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('cf_photo_files'));
  tearDown(() => tmp.deleteSync(recursive: true));

  PhotoInfo read(String name, List<int> bytes) =>
      readPhotoInfo(put(tmp.path, name, bytes).path, photoKindOf(name)!);

  test('a JPEG: size, which way is up, when it was taken', () {
    final i = read('a.jpg',
        jpegPhoto('x', orientation: 6, taken: '2026:12:20 10:11:12'));
    expect((i.width, i.height, i.orientation), (2400, 1600, 6));
    expect(i.taken, '2026:12:20 10:11:12');
    expect(i.problem, isNull);
    expect(i.print, hasLength(64));
  });

  for (final big in [false, true]) {
    test('a NEF (${big ? 'big' : 'little'}-endian): the camera\'s JPEG '
        'inside, turned like the photo', () {
      final f = put(tmp.path, 'a.nef', nefPhoto('x', orientation: 8, big: big));
      final i = readPhotoInfo(f.path, PhotoKind.raw);
      expect((i.best!.width, i.best!.height, i.orientation), (2400, 1600, 8));
      expect(i.problem, isNull);
      final jpeg = readPicture(f.path, PhotoKind.raw, i)!;
      final copy = readPhotoInfo(put(tmp.path, 'b.jpg', jpeg).path, PhotoKind.jpeg);
      expect((copy.width, copy.height, copy.orientation), (2400, 1600, 8));
      expect(copy.problem, isNull);
    });
  }

  test('a NEF with only a small picture, or none, says so', () {
    final small = read('s.nef', nefPhoto('x', picture: drawnSmall));
    expect(small.problem, PhotoProblem.smallPicture);
    expect(small.best!.width, 600);
    final none = read('n.nef', nefPhoto('x', noPicture: true));
    expect(none.problem, PhotoProblem.noPicture);
    expect(readPicture(p.join(tmp.path, 'n.nef'), PhotoKind.raw, none), isNull);
  });

  test('broken files: empty, cut off, wrong ending, no camera data, gone', () {
    expect(read('e.jpg', []).problem, PhotoProblem.empty);
    expect(read('e.nef', []).problem, PhotoProblem.empty);
    final jpeg = jpegPhoto('x'), nef = nefPhoto('x');
    expect(read('c.jpg', jpeg.sublist(0, jpeg.length ~/ 2)).problem,
        PhotoProblem.cutOff);
    expect(read('c.nef', nef.sublist(0, nef.length ~/ 2)).problem,
        PhotoProblem.cutOff);
    expect(read('t.jpg', 'this is only text, no photo'.codeUnits).problem,
        PhotoProblem.notAPhoto);
    expect(read('t.nef', 'this is only text, no photo'.codeUnits).problem,
        PhotoProblem.notAPhoto);
    expect(read('r.jpg', nef).problem, PhotoProblem.notAPhoto,
        reason: 'a RAW file called .jpg');
    final named = read('j.nef', jpeg);
    expect((named.problem, named.width), (null, 2400),
        reason: 'a JPEG called .nef can still be shown');
    final plain = read('p.jpg', drawnBig);
    expect((plain.problem, plain.taken, plain.orientation), (null, null, 1));
    expect(readPhotoInfo(p.join(tmp.path, 'gone.jpg'), PhotoKind.jpeg).problem,
        PhotoProblem.missing);
  });

  test('cut off or scrambled at any place: an answer, never a crash', () {
    final jpeg = jpegPhoto('x', picture: drawnSmall, taken: '2026:01:01 00:00:00');
    final nef = nefPhoto('x', picture: drawnSmall);
    for (var n = 0; n < 700; n++) {
      read('c.jpg', jpeg.sublist(0, n));
      read('c.nef', nef.sublist(0, n));
      for (final (name, good) in [('s.jpg', jpeg), ('s.nef', nef)]) {
        final bad = Uint8List.fromList(good);
        for (var k = 0; k < 4; k++) {
          bad[(n * 7 + k * 131) % 700] = (n * 31 + k * 77) & 0xFF;
        }
        final f = put(tmp.path, name, bad);
        final kind = photoKindOf(name)!;
        readPicture(f.path, kind, readPhotoInfo(f.path, kind));
      }
    }
  });

  test('the reader: on its own isolates, the picture as bytes', () async {
    put(tmp.path, 'a.nef', nefPhoto('x', orientation: 6));
    put(tmp.path, 'b.jpg', []);
    final reader = PhotoReader();
    final photos = (await reader.scan(tmp.path)).photos;
    final raw = photos.first.raw!, empty = photos.last.jpeg!;
    final info = await reader.info(raw);
    expect(info.orientation, 6);
    expect(raw.print, info.print);
    expect((await reader.picture(raw))!.length, greaterThan(drawnBig.length));
    expect((await reader.info(empty)).problem, PhotoProblem.empty);
    reader.pause();
    final later = reader.info(
        PhotoFile(path: raw.path, kind: PhotoKind.raw, size: 1, modifiedMs: 1),
        when: ReadWhen.later);
    expect(reader.busy, isTrue);
    reader.resume();
    expect((await later).orientation, 6);
    reader.close();
    await expectLater(
        reader.info(PhotoFile(
            path: 'x', kind: PhotoKind.raw, size: 1, modifiedMs: 1)),
        throwsA(isA<PhotoReadCancelled>()));
  });

  test('the reader: what the screen needs goes ahead of the whole folder',
      () async {
    putPairs(tmp.path, 40);
    final reader = PhotoReader(workers: 1);
    addTearDown(reader.close);
    final photos = (await reader.scan(tmp.path)).photos;
    final order = <String>[];
    final all = [
      for (final f in photos)
        reader
            .info(f.jpeg!, when: ReadWhen.later)
            .then((_) => order.add(f.title)),
    ];
    // Asked for again, now for the screen: not read twice, but sooner.
    await reader.info(photos.last.jpeg!, when: ReadWhen.soon);
    await Future.wait(all);
    expect(order.indexOf(photos.last.title), lessThan(3));
    expect(order.toSet(), hasLength(40));
  });

  test('the cache can be emptied, keeps to its size, and only removes its '
      'own files', () async {
    final dir = p.join(tmp.path, 'cache');
    final cache = PhotoCache(dir, maxBytes: 250);
    final other = put(dir, 'something else.png', List.filled(1000, 1));
    for (var i = 0; i < 5; i++) {
      final f = PhotoFile(
          path: '/x/$i.jpg', kind: PhotoKind.jpeg, size: 1, modifiedMs: 1);
      await cache.put(cache.pathFor(f, 400), Uint8List(100));
    }
    expect(await cache.size(), 500);
    await cache.tidy();
    expect(await cache.size(), 200);
    await cache.empty();
    expect(await cache.size(), 0);
    expect(other.existsSync(), isTrue);
    expect(await PhotoCache(p.join(tmp.path, 'none')).size(), 0);
  });

  test('fitSide keeps the shape and never makes bigger', () {
    expect(fitSide(6000, 4000, 400), (400, 266));
    expect(fitSide(4000, 6000, 600), (400, 600));
    expect(fitSide(300, 200, 400), (300, 200));
    expect(fitSide(300, 200, 0), (300, 200));
  });
}
