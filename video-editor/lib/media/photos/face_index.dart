// What the faces in photos look like, as rows of numbers, so that photos
// are looked through only once. In a folder of the app's own on this
// computer; it holds no name, no picture and no path. Who somebody is, is
// in the photo library (PhotoMarks.faces). Pure Dart.

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../core/photos/face_match.dart';
import '../../core/photos/photo_library.dart';

/// The file that tells faces apart: SFace of OpenCV's model zoo (Apache 2.0).
/// It does not come with ClipForge, because nobody says which photos it was
/// made from; whoever wants names gives it to ClipForge once.
const String kFaceModelName = 'face_recognition_sface_2021dec.onnx';
const String kFaceModelSha =
    '0ba9fbfa01b5270c96627c4ef784da859931e02f04419c829e83484087c34e79';
const String kFaceModelPage =
    'https://github.com/opencv/opencv_zoo/blob/main/models/face_recognition_sface/$kFaceModelName';

class FaceIndex {
  FaceIndex(this.dir);
  final String dir;

  /// One line for each photo. Another way of looking gets another number.
  File get _file => File(p.join(dir, 'faces-1.jsonl'));
  File get model => File(p.join(dir, kFaceModelName));

  final Map<String, List<FoundFace>> _known = {};
  Future<void> _writing = Future.value();

  /// By [FileMark.print]; null: not looked at yet.
  List<FoundFace>? operator [](String? print) => _known[print];

  /// The faces of the file that [record] shows first.
  List<FoundFace>? of(PhotoRecord record) =>
      this[(record.files[PhotoKind.jpeg] ?? record.files[PhotoKind.raw])?.print];

  Future<void> load() async {
    if (!await _file.exists()) return;
    final path = _file.path;
    _known.addAll(await Isolate.run(() => _read(path)));
  }

  /// Notes what was found in the photo [print].
  Future<void> add(String print, List<FoundFace> faces) {
    _known[print] = faces;
    final line = jsonEncode({
      'photo': print,
      'faces': [
        for (final f in faces)
          {'at': f.at, 'who': base64Encode(Uint8List.sublistView(f.who))},
      ],
    });
    return _write(() async {
      await Directory(dir).create(recursive: true);
      // A new line first: the last one may be half written.
      await _file.writeAsString('\n$line', mode: FileMode.append);
    });
  }

  /// Takes [path] as the model when it is the right file.
  Future<bool> useModel(String path) async {
    final sum = await Isolate.run(() async =>
        '${await sha256.bind(File(path).openRead()).first}');
    if (sum != kFaceModelSha) return false;
    await Directory(dir).create(recursive: true);
    final tmp = await File(path).copy('${model.path}.tmp');
    await tmp.rename(model.path);
    return true;
  }

  /// Forgets every face; the model stays.
  Future<void> forget() {
    _known.clear();
    return _write(() async {
      if (await _file.exists()) await _file.delete();
    });
  }

  Future<void> _write(Future<void> Function() work) =>
      _writing = _writing.catchError((Object _) {}).then((_) => work());
}

Map<String, List<FoundFace>> _read(String path) {
  final out = <String, List<FoundFace>>{};
  for (final line in const LineSplitter()
      .convert(utf8.decode(File(path).readAsBytesSync(), allowMalformed: true))) {
    if (line.isEmpty) continue;
    try {
      final j = jsonDecode(line) as Map;
      out[j['photo'] as String] = [
        for (final f in j['faces'] as List)
          FoundFace([for (final v in f['at'] as List) (v as num).toDouble()],
              Int8List.sublistView(base64Decode(f['who'] as String))),
      ];
    } catch (_) {
      // Half a line: that photo is looked at again.
    }
  }
  return out;
}
