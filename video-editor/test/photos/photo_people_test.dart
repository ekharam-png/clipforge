// Faces and names: sorting, undo, forgetting, what is kept where, and the
// People window. The faces are drawn; no person is in them.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:clipforge/core/photos/face_match.dart';
import 'package:clipforge/core/photos/photo_filter.dart';
import 'package:clipforge/core/photos/photo_library.dart';
import 'package:clipforge/core/photos/photo_marker.dart';
import 'package:clipforge/core/photos/photo_scan.dart';
import 'package:clipforge/core/photos/photo_store.dart';
import 'package:clipforge/media/photos/face_index.dart';
import 'package:clipforge/media/photos/photo_engine.dart';
import 'package:clipforge/ui/photos/photo_session.dart';
import 'package:clipforge/ui/photos/photos_screen.dart';
import 'package:clipforge/ui/theme.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'photo_support.dart';

const _box = [.3, .2, .7, .8];

/// A face of person number [who]; [n]: another photo of them.
FoundFace face(int who, [int n = 0, List<double> at = _box]) {
  final r = math.Random(who), other = math.Random(who * 1000 + n);
  return FoundFace(at, FoundFace.pack([
    for (var i = 0; i < 128; i++)
      r.nextDouble() - .5 + (other.nextDouble() - .5) * .5,
  ]));
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory(
      Directory.systemTemp.createTempSync('cf people ').resolveSymbolicLinksSync()));
  tearDown(() => tmp.deleteSync(recursive: true));

  Photo photo(int i) => Photo(
      dir: '/shoot',
      key: 'dsc_$i',
      jpeg: PhotoFile(path: '/shoot/DSC_$i.JPG', kind: PhotoKind.jpeg, size: 1, modifiedMs: 1, print: 'print$i'));

  group('sorting', () {
    test('a person with a name is offered, the rest comes in groups', () {
      final faces = [face(1, 1), face(2, 1), face(3, 1), face(2, 2), face(1, 2)];
      final got = sortFaces(faces, {'anna': [face(1)]});
      expect(got.offers, {0: 'anna', 4: 'anna'});
      expect(got.groups, [[1, 3], [2]]);
    });
    test('who it is not is not offered again; two alike people: nobody', () {
      expect(sortFaces([face(1, 1)], {'anna': [face(1)]}, [{'anna'}]).offers, isEmpty);
      expect(sortFaces([face(1, 1)], {'anna': [face(1)], 'twin': [face(1)]}).offers, isEmpty);
      expect(sortFaces([face(1)], const {}).groups, [[0]]);
    });
  });

  group('names', () {
    late PhotoMarker m;
    late String a, b;
    setUp(() {
      m = PhotoMarker(PhotoLibraryData.fresh());
      a = m.ensureRecord(photo(1));
      b = m.ensureRecord(photo(2));
    });

    test('naming, the same person again, renaming, deleting; all undone', () {
      final anna = m.nameFaces({a: [_box]}, ' Anna ')!;
      expect(m.nameFaces({b: [_box]}, 'anna')!.id, anna.id);
      expect(m.people.single.name, 'Anna');
      expect(m.record(b)!.marks.people, {anna.id});
      expect(m.renamePerson(anna.id, 'Anna B'), isTrue);
      m.removePerson(anna.id);
      expect(m.people, isEmpty);
      expect(m.record(a)!.marks.isEmpty, isTrue);
      m.undo();
      expect(m.people.single.name, 'Anna B');
      expect(m.record(a)!.marks.people, {anna.id});
      for (var i = 0; i < 3; i++) {
        m.undo();
      }
      expect(m.people, isEmpty);
      expect(m.canUndo, isFalse);
      expect(m.nameFaces({a: [_box]}, '  '), isNull);
    });

    test('not this person; another name replaces the first', () {
      final anna = m.nameFaces({a: [_box]}, 'Anna')!;
      m.nameFaces({a: [_box]}, 'Anna', no: true);
      expect(m.record(a)!.marks.people, isEmpty);
      expect(m.record(a)!.marks.faces.single.no, isTrue);
      final bob = m.nameFaces({a: [_box]}, 'Bob')!;
      expect(m.record(a)!.marks.people, {bob.id});
      expect(const PhotoFilter().copyWith(people: {bob.id})
          .matches(photo(1), m.record(a)!.marks), isTrue);
      expect(const PhotoFilter().copyWith(people: {anna.id})
          .matches(photo(1), m.record(a)!.marks), isFalse);
      // Another face in the same photo stays who it is.
      m.nameFaces({a: [const [.0, .0, .1, .1]]}, 'Anna');
      expect(m.record(a)!.marks.people, {anna.id, bob.id});
    });

    test('they are kept in the file, and steps never say who', () async {
      m.nameFaces({a: [_box]}, 'Anna');
      m.changeEach({a: (x) => x.withStars(4)}, '4 stars');
      final again = PhotoLibraryData.fromJson(
          (jsonDecode(jsonEncode(m.data.toJson())) as Map).cast());
      expect(again.people.single.name, 'Anna');
      expect(again.records.first.marks, m.record(a)!.marks);
      expect([for (final s in m.data.undo) s.name].join(), isNot(contains('Anna')));
    });

    test('forgetting leaves nothing, also not in the steps', () async {
      final store = PhotoStore(p.join(tmp.path, 'marks'));
      m.nameFaces({a: [_box]}, 'Anna');
      await store.save(m.data);
      await store.load();
      m.changeEach({a: (x) => x.withStars(4)}, '4 stars');
      m.renamePerson(m.people.single.id, 'Annabel');
      m.undo();
      m.forgetPeople();
      expect(m.canRedo, isFalse);
      expect(m.undoName, '4 stars');
      expect(m.record(a)!.marks, stars(4));
      await PhotoStore(store.dir).save(m.data);
      await store.dropPrevious();
      for (final f in Directory(store.dir).listSync().cast<File>()) {
        expect(f.readAsStringSync(), isNot(contains('Anna')), reason: f.path);
      }
      m.undo();
      expect(m.record(a)!.marks.isEmpty, isTrue);
      expect(m.canUndo, isFalse);
    });
  });

  test('the list of faces: kept, half a line, forgotten', () async {
    final dir = p.join(tmp.path, 'faces');
    final index = FaceIndex(dir);
    await Future.wait([index.add('one', [face(1), face(2)]), index.add('two', const [])]);
    final file = Directory(dir).listSync().single as File;
    file.writeAsStringSync('\n{"photo":"thr', mode: FileMode.append);
    await index.add('four', [face(4)]);
    final again = FaceIndex(dir);
    await again.load();
    expect(again['one']!.last.like(face(2)), closeTo(1, .001));
    expect(again['one']!.first.at, _box);
    expect(again['two'], isEmpty);
    expect(again['three'], isNull);
    expect(again['four'], hasLength(1));
    await again.forget();
    expect(Directory(dir).listSync(), isEmpty);
    expect(await again.useModel(put(tmp.path, 'x.onnx', [1, 2]).path), isFalse);
    expect(again.model.existsSync(), isFalse);
  });

  group('the engine', () {
    Uint8List drawn(String name) =>
        File('test/photos/fixtures/$name.jpg').readAsBytesSync();

    test('a wrong model says so', () async {
      final engine = PhotoEngine();
      addTearDown(engine.close);
      final wrong = put(tmp.path, 'wrong ñ.onnx', List.filled(500, 7)).path;
      await expectLater(engine.faces(drawn('drawn_face'), model: wrong),
          throwsA(isA<PhotoEngineError>()));
    });

    final model = File('build/face-model/$kFaceModelName');
    test('finds a drawn face where it is, and knows it again', () async {
      final engine = PhotoEngine();
      addTearDown(engine.close);
      final index = FaceIndex(p.join(tmp.path, 'fäces'));
      expect(await index.useModel(model.path), isTrue);
      Future<List<FoundFace>> find(Uint8List jpeg) =>
          engine.faces(jpeg, model: index.model.path);
      final one = (await find(drawn('drawn_face'))).single;
      expect(one.at[0], closeTo(.35, .06));
      expect(one.at[2], closeTo(.65, .06));
      expect(one.who, hasLength(128));
      // The same drawing upright by its camera note: the same place.
      final again = (await find(jpegPhoto('x', picture: drawn('drawn_face')))).single;
      expect(again.like(one), greaterThan(.99));
      expect(await find(drawnBig), isEmpty);
      expect(await find(drawn('drawn_face_2')), hasLength(1));
    }, skip: model.existsSync() ? false : 'run tool/photos/get_face_model.py');
  });

  testWidgets('the People window', (t) async {
    final shoot = p.join(tmp.path, 'Party'), faces = p.join(tmp.path, 'faces');
    // Anna, Anna, Bob, Anna, somebody who looks like Anna here.
    final index = FaceIndex(faces);
    await t.runAsync(() async {
      for (final (i, who) in const [1, 1, 2, 1, 1].indexed) {
        put(shoot, 'P$i.JPG', jpegPhoto('party $i', picture: drawnSmall));
        final read = scanAndRead(shoot).singleWhere((f) => f.title == 'P$i');
        await index.add(read.main.print!, [face(who, i)]);
      }
      put(faces, kFaceModelName, [1]);
    });
    final seal = sealOf(shoot);
    t.view
      ..physicalSize = const Size(1280, 800)
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(ProviderScope(
      overrides: [
        photosSupportedProvider.overrideWithValue(true),
        photoDataDirProvider.overrideWithValue(() async => p.join(tmp.path, 'marks')),
        photoCacheDirProvider.overrideWithValue(() async => p.join(tmp.path, 'small')),
        photoFacesDirProvider.overrideWithValue(() async => faces),
        recycleBinProvider.overrideWithValue(FolderBin(p.join(tmp.path, 'bin'))),
      ],
      child: MaterialApp(theme: buildAppTheme(), home: const PhotosScreen()),
    ));
    Future<void> until(bool Function() ok, String what) async {
      for (var i = 0; i < 800; i++) {
        if (ok()) return;
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await t.pump(const Duration(milliseconds: 20));
      }
      fail('waited too long for: $what');
    }

    PhotoSession? now() => t.state<PhotosScreenState>(find.byType(PhotosScreen)).session;
    await until(() => now() != null, 'the page');
    final s = now()!;
    var done = false;
    s.openFolder(shoot).then((_) => s.allDone).then((_) => done = true);
    await until(() => done, 'the photos');
    Finder key(String k) => find.byKey(ValueKey(k));
    Future<void> tap(String k) async {
      await t.tap(key(k).first);
      await t.pump(const Duration(milliseconds: 400));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
      await t.pump(const Duration(milliseconds: 400));
    }

    List<int> named(String name) {
      final id = s.marker.people.where((t) => t.name == name).firstOrNull?.id;
      return [
        for (final (i, f) in s.photos.indexed)
          if (s.marksOf(f).people.contains(id)) i,
      ];
    }

    await tap('photos-people');
    await until(() => key('people-name-0').evaluate().isNotEmpty, 'the faces');
    expect(find.text('Looked at every photo in this folder'), findsOneWidget);
    expect(find.text('5 faces'), findsOneWidget);
    // Named once: the others are offered, not named.
    await tap('people-name-0');
    await t.enterText(key('people-who-text'), 'Anna');
    await tap('people-who-save');
    await until(() => key('people-yes').evaluate().isNotEmpty, 'the question');
    expect(named('Anna'), [0]);
    expect(find.text('Yes, 3 faces of Anna'), findsOneWidget);
    // The last one is somebody else.
    await tap('people-offer P4');
    await tap('people-yes');
    await until(() => named('Anna').length == 3, 'the names');
    expect(named('Anna'), [0, 1, 3]);
    await until(() => key('people-yes').evaluate().isEmpty, 'no more questions');
    expect(s.people.groups.expand((g) => g), hasLength(2));
    // A wrong one is taken away again.
    await tap('people-sure P3');
    expect(named('Anna'), [0, 1]);
    s.undo();
    expect(named('Anna'), [0, 1, 3]);
    await tap('people-close');
    // The list at the left shows only her photos.
    await tap('person Anna');
    expect([for (final f in s.visible) f.title], ['P0', 'P1', 'P3']);
    // Forgetting everything.
    await tap('person Anna');
    await tap('photos-undo');
    await tap('photos-redo');
    await t.tap(find.byTooltip('Find faces and name them'));
    await t.pump(const Duration(milliseconds: 400));
    await tap('people-more');
    await t.tap(find.text('Forget all faces and names…'));
    await t.pump(const Duration(milliseconds: 400));
    await tap('people-forget-yes');
    await until(() => s.marker.people.isEmpty && !File(p.join(faces, 'faces-1.jsonl')).existsSync(), 'forgotten');
    await until(() => s.people.groups.isEmpty, 'no faces left');
    await tap('people-close');
    expect(sealOf(shoot), seal);
    done = false;
    s.finish().then((_) => done = true);
    await until(() => done, 'saved');
    await t.pumpWidget(const SizedBox());
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await t.pump(const Duration(seconds: 5));
    expect(t.takeException(), isNull);
  });
}
