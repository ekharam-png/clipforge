// The Recycle Bin of Windows and the Trash of a Mac, asked directly (the
// `ffi` package the app already has; no other package).
//
// The one rule: a file is never deleted for good.
// - Windows: IFileOperation tells, right before each file, whether it will
//   go to the Recycle Bin or be deleted (a drive without one, a file too
//   big for it, "remove files immediately" in its properties). In the
//   second case ClipForge says no and Windows leaves the file alone. The
//   older SHFileOperation would silently delete such files.
// - Mac: NSFileManager's trashItemAtURL only ever moves to the Trash and
//   fails when the volume has none.

import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import '../../core/photos/photo_rejects.dart';

RecycleBin systemRecycleBin() => Platform.isWindows
    ? WindowsRecycleBin()
    : Platform.isMacOS
        ? MacTrash()
        : NoRecycleBin();

/// Systems ClipForge's Photos page is not made for (Linux while testing).
class NoRecycleBin implements RecycleBin {
  @override
  String get name => 'Recycle Bin';
  static const _why = 'ClipForge can use the Recycle Bin on Windows and the '
      'Trash on a Mac only. Nothing was moved.';
  @override
  Future<String?> refusal(String dir) async => _why;
  @override
  Future<List<RecycleResult>> move(List<String> paths) async =>
      [for (final f in paths) RecycleResult(f, moved: false, why: _why)];
}

// Windows -----------------------------------------------------------------------

typedef _Hr0 = Int32 Function(Pointer<Void>);
typedef _VTable = Pointer<Pointer<NativeFunction<_Hr0>>>;

class WindowsRecycleBin implements RecycleBin {
  @override
  String get name => 'Recycle Bin';

  @override
  Future<String?> refusal(String dir) =>
      Isolate.run(() => refusalForDriveType(_driveType(dir)));

  /// By GetDriveType's number. Only fixed disks have a Recycle Bin.
  static String? refusalForDriveType(int type) => switch (type) {
        3 => null,
        2 => 'These photos are on a memory card or USB stick, which has no '
            'Recycle Bin: deleting there would be for good. Nothing was '
            'moved. Copy the photos to your computer first.',
        4 => 'These photos are on a network drive, which has no Recycle '
            'Bin: deleting there would be for good. Nothing was moved.',
        _ => 'Windows has no Recycle Bin for the drive of these photos. '
            'Nothing was moved.',
      };

  @override
  Future<List<RecycleResult>> move(List<String> paths) =>
      Isolate.run(() => _moveOnWindows(paths));
}

int _driveType(String dir) => using((a) {
      final kernel = DynamicLibrary.open('kernel32.dll');
      final volumeOf = kernel.lookupFunction<
          Int32 Function(Pointer<Utf16>, Pointer<Utf16>, Uint32),
          int Function(Pointer<Utf16>, Pointer<Utf16>, int)>('GetVolumePathNameW');
      final typeOf = kernel.lookupFunction<Uint32 Function(Pointer<Utf16>),
          int Function(Pointer<Utf16>)>('GetDriveTypeW');
      const room = 1024;
      final volume = a<Uint16>(room).cast<Utf16>();
      if (volumeOf(dir.toNativeUtf16(allocator: a), volume, room) == 0) return 0;
      return typeOf(volume);
    });

Pointer<T> _method<T extends NativeType>(Pointer<Void> object, int index) =>
    (object.cast<_VTable>().value + index).value.cast<T>();

void _release(Pointer<Void> object) {
  if (object == nullptr) return;
  _method<NativeFunction<Uint32 Function(Pointer<Void>)>>(object, 2)
      .asFunction<int Function(Pointer<Void>)>()(object);
}

Pointer<Uint8> _guid(Allocator a, String text) {
  final hex = text.replaceAll('-', '');
  final v = [
    for (var i = 0; i < 32; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)
  ];
  const order = [3, 2, 1, 0, 5, 4, 7, 6, 8, 9, 10, 11, 12, 13, 14, 15];
  final out = a<Uint8>(16);
  for (var i = 0; i < 16; i++) {
    out[i] = v[order[i]];
  }
  return out;
}

const int _ok = 0;
const int _noInterface = -2147467262; // 0x80004002
const int _abort = -2147467260; // 0x80004004
/// TSF_DELETE_RECYCLE_IF_POSSIBLE: this file will go to the Recycle Bin.
const int _willRecycle = 0x80;

String _code(int hr) =>
    '0x${hr.toUnsigned(32).toRadixString(16).padLeft(8, '0')}';

/// Everything on one thread, as Windows wants it: this function never
/// waits for anything in between.
List<RecycleResult> _moveOnWindows(List<String> paths) => using((a) {
      final ole = DynamicLibrary.open('ole32.dll');
      final shell = DynamicLibrary.open('shell32.dll');
      final start = ole.lookupFunction<Int32 Function(Pointer<Void>, Uint32),
          int Function(Pointer<Void>, int)>('CoInitializeEx');
      final stop =
          ole.lookupFunction<Void Function(), void Function()>('CoUninitialize');
      final create = ole.lookupFunction<
          Int32 Function(Pointer<Uint8>, Pointer<Void>, Uint32, Pointer<Uint8>,
              Pointer<Pointer<Void>>),
          int Function(Pointer<Uint8>, Pointer<Void>, int, Pointer<Uint8>,
              Pointer<Pointer<Void>>)>('CoCreateInstance');
      final itemFor = shell.lookupFunction<
          Int32 Function(Pointer<Utf16>, Pointer<Void>, Pointer<Uint8>,
              Pointer<Pointer<Void>>),
          int Function(Pointer<Utf16>, Pointer<Void>, Pointer<Uint8>,
              Pointer<Pointer<Void>>)>('SHCreateItemFromParsingName');

      List<RecycleResult> none(String why) =>
          [for (final f in paths) RecycleResult(f, moved: false, why: why)];

      final started = start(nullptr, 0x2 | 0x4);
      if (started < 0) {
        return none('Windows did not start the move (${_code(started)}).');
      }
      final sink = _Sink(a);
      var operation = nullptr.cast<Void>();
      final items = <Pointer<Void>>[];
      final why = <String, String>{};
      try {
        final out = a<Pointer<Void>>();
        var hr = create(
            _guid(a, '3ad05575-8857-4850-9277-11b85bdb8e09'),
            nullptr,
            1 | 4,
            _guid(a, '947aab5f-0a5c-4c13-b4d6-4bf7836fc9f8'),
            out);
        if (hr < 0) return none('Windows did not start the move (${_code(hr)}).');
        operation = out.value;
        // Silent, no questions, no error windows, undo (= Recycle Bin),
        // no "connected" files, recycle on delete.
        const flags = 0x4 | 0x10 | 0x400 | 0x40 | 0x2000 | 0x00080000;
        hr = _method<NativeFunction<Int32 Function(Pointer<Void>, Uint32)>>(
                operation, 5)
            .asFunction<int Function(Pointer<Void>, int)>()(operation, flags);
        if (hr < 0) return none('Windows did not start the move (${_code(hr)}).');
        final delete = _method<
                NativeFunction<
                    Int32 Function(Pointer<Void>, Pointer<Void>,
                        Pointer<Void>)>>(operation, 18)
            .asFunction<
                int Function(Pointer<Void>, Pointer<Void>, Pointer<Void>)>();
        final itemId = _guid(a, '43826d1e-e718-42ee-bc55-a1e261c37bfe');
        for (final path in paths) {
          out.value = nullptr;
          hr = itemFor(path.toNativeUtf16(allocator: a), nullptr, itemId, out);
          if (hr >= 0) {
            items.add(out.value);
            hr = delete(operation, out.value, sink.object);
          }
          if (hr < 0) why[path] = 'Windows could not take it (${_code(hr)}).';
        }
        hr = _method<NativeFunction<_Hr0>>(operation, 21)
            .asFunction<int Function(Pointer<Void>)>()(operation);
        // What counts is what is on the disk now.
        return [
          for (final path in paths)
            if (!File(path).existsSync() && !why.containsKey(path))
              RecycleResult(path, moved: true)
            else
              RecycleResult(path,
                  moved: false,
                  why: why[path] ??
                      (sink.refused
                          ? 'Windows would have deleted it for good instead '
                              'of moving it to the Recycle Bin, so it was '
                              'left alone.'
                          : 'Windows did not move it'
                              '${hr < 0 ? ' (${_code(hr)})' : ''}. It may be '
                              'open in another program.')),
        ];
      } finally {
        items.forEach(_release);
        _release(operation);
        sink.close();
        stop();
      }
    });

/// The object Windows asks before each file (IFileOperationProgressSink).
class _Sink {
  _Sink(Allocator a) {
    final any = a<Pointer<Void>>(19);
    void put(int i, NativeCallable<Function> c) {
      _calls.add(c);
      any[i] = c.nativeFunction.cast();
    }

    final known = [
      _guid(a, '00000000-0000-0000-c000-000000000046'),
      _guid(a, '04b0f1a7-9490-44bc-96e1-4296a31252e2'),
    ];
    bool same(Pointer<Uint8> x, Pointer<Uint8> y) {
      for (var i = 0; i < 16; i++) {
        if (x[i] != y[i]) return false;
      }
      return true;
    }

    put(
        0,
        NativeCallable<
                Int32 Function(Pointer<Void>, Pointer<Uint8>,
                    Pointer<Pointer<Void>>)>.isolateLocal(
            (Pointer<Void> self, Pointer<Uint8> id, Pointer<Pointer<Void>> out) {
          final yes = known.any((k) => same(k, id));
          out.value = yes ? self : nullptr;
          return yes ? _ok : _noInterface;
        }, exceptionalReturn: _noInterface));
    // Lives as long as the operation; nobody else frees it.
    int count(Pointer<Void> _) => 1;
    for (final i in [1, 2]) {
      put(
          i,
          NativeCallable<Uint32 Function(Pointer<Void>)>.isolateLocal(count,
              exceptionalReturn: 1));
    }
    int yes0(Pointer<Void> _) => _ok;
    for (final i in [3, 16, 17, 18]) {
      put(
          i,
          NativeCallable<Int32 Function(Pointer<Void>)>.isolateLocal(yes0,
              exceptionalReturn: _abort));
    }
    put(
        4,
        NativeCallable<Int32 Function(Pointer<Void>, Int32)>.isolateLocal(
            (Pointer<Void> _, int _) => _ok,
            exceptionalReturn: _ok));
    // Renaming, moving, copying and making files: not asked for, so no.
    int no3(Pointer<Void> _, int _, Pointer<Void> _, Pointer<Void> _) => _abort;
    for (final i in [5, 13]) {
      put(
          i,
          NativeCallable<
              Int32 Function(Pointer<Void>, Uint32, Pointer<Void>,
                  Pointer<Void>)>.isolateLocal(no3, exceptionalReturn: _abort));
    }
    put(
        6,
        NativeCallable<
                Int32 Function(Pointer<Void>, Uint32, Pointer<Void>,
                    Pointer<Void>, Int32, Pointer<Void>)>.isolateLocal(
            (Pointer<Void> _, int _, Pointer<Void> _, Pointer<Void> _, int _,
                    Pointer<Void> _) =>
                _ok,
            exceptionalReturn: _ok));
    int no4(Pointer<Void> _, int _, Pointer<Void> _, Pointer<Void> _,
            Pointer<Void> _) =>
        _abort;
    for (final i in [7, 9]) {
      put(
          i,
          NativeCallable<
              Int32 Function(Pointer<Void>, Uint32, Pointer<Void>,
                  Pointer<Void>, Pointer<Void>)>.isolateLocal(no4,
              exceptionalReturn: _abort));
    }
    int yes6(Pointer<Void> _, int _, Pointer<Void> _, Pointer<Void> _,
            Pointer<Void> _, int _, Pointer<Void> _) =>
        _ok;
    for (final i in [8, 10]) {
      put(
          i,
          NativeCallable<
              Int32 Function(
                  Pointer<Void>,
                  Uint32,
                  Pointer<Void>,
                  Pointer<Void>,
                  Pointer<Void>,
                  Int32,
                  Pointer<Void>)>.isolateLocal(yes6, exceptionalReturn: _ok));
    }
    // Before each file: only when it goes to the Recycle Bin.
    put(
        11,
        NativeCallable<
                Int32 Function(
                    Pointer<Void>, Uint32, Pointer<Void>)>.isolateLocal(
            (Pointer<Void> _, int flags, Pointer<Void> _) {
          if (flags & _willRecycle != 0) return _ok;
          refused = true;
          return _abort;
        }, exceptionalReturn: _abort));
    put(
        12,
        NativeCallable<
                Int32 Function(Pointer<Void>, Uint32, Pointer<Void>, Int32,
                    Pointer<Void>)>.isolateLocal(
            (Pointer<Void> _, int _, Pointer<Void> _, int _, Pointer<Void> _) =>
                _ok,
            exceptionalReturn: _ok));
    put(
        14,
        NativeCallable<
                Int32 Function(Pointer<Void>, Uint32, Pointer<Void>,
                    Pointer<Void>, Pointer<Void>, Uint32, Int32,
                    Pointer<Void>)>.isolateLocal(
            (Pointer<Void> _, int _, Pointer<Void> _, Pointer<Void> _,
                    Pointer<Void> _, int _, int _, Pointer<Void> _) =>
                _ok,
            exceptionalReturn: _ok));
    put(
        15,
        NativeCallable<Int32 Function(Pointer<Void>, Uint32, Uint32)>.isolateLocal(
            (Pointer<Void> _, int _, int _) => _ok,
            exceptionalReturn: _ok));
    object = (a<Pointer<Void>>()..value = any.cast()).cast();
  }

  late final Pointer<Void> object;
  final List<NativeCallable<Function>> _calls = [];

  /// Windows was about to delete a file for good and was told no.
  bool refused = false;

  void close() {
    for (final c in _calls) {
      c.close();
    }
  }
}

// Mac ---------------------------------------------------------------------------

class MacTrash implements RecycleBin {
  @override
  String get name => 'Trash';

  /// The Mac itself refuses, file by file, when a volume has no Trash; a
  /// network volume or a card can have one.
  @override
  Future<String?> refusal(String dir) async => null;

  @override
  Future<List<RecycleResult>> move(List<String> paths) =>
      Isolate.run(() => _moveOnMac(paths));
}

typedef _Id = Pointer<Void>;

List<RecycleResult> _moveOnMac(List<String> paths) => using((a) {
      DynamicLibrary.open(
          '/System/Library/Frameworks/Foundation.framework/Foundation');
      final objc = DynamicLibrary.open('/usr/lib/libobjc.A.dylib');
      final classOf = objc.lookupFunction<_Id Function(Pointer<Utf8>),
          _Id Function(Pointer<Utf8>)>('objc_getClass');
      final selector = objc.lookupFunction<_Id Function(Pointer<Utf8>),
          _Id Function(Pointer<Utf8>)>('sel_registerName');
      final push = objc.lookupFunction<_Id Function(), _Id Function()>(
          'objc_autoreleasePoolPush');
      final pop = objc.lookupFunction<Void Function(_Id), void Function(_Id)>(
          'objc_autoreleasePoolPop');
      final send = objc.lookup<NativeFunction<_Id Function(_Id, _Id)>>(
          'objc_msgSend');
      final send0 = send.asFunction<_Id Function(_Id, _Id)>();
      final send1 = send
          .cast<NativeFunction<_Id Function(_Id, _Id, Pointer<Void>)>>()
          .asFunction<_Id Function(_Id, _Id, Pointer<Void>)>();
      final trash = send
          .cast<
              NativeFunction<
                  Bool Function(_Id, _Id, _Id, Pointer<_Id>, Pointer<_Id>)>>()
          .asFunction<
              bool Function(_Id, _Id, _Id, Pointer<_Id>, Pointer<_Id>)>();
      _Id cls(String n) => classOf(n.toNativeUtf8(allocator: a));
      _Id sel(String n) => selector(n.toNativeUtf8(allocator: a));
      String? text(_Id string) {
        if (string == nullptr) return null;
        final p = send0(string, sel('UTF8String'));
        return p == nullptr ? null : p.cast<Utf8>().toDartString();
      }

      final pool = push();
      try {
        final manager = send0(cls('NSFileManager'), sel('defaultManager'));
        final out = <RecycleResult>[];
        for (final path in paths) {
          final string = send1(cls('NSString'), sel('stringWithUTF8String:'),
              path.toNativeUtf8(allocator: a).cast());
          final url = send1(cls('NSURL'), sel('fileURLWithPath:'), string);
          final now = a<_Id>()..value = nullptr;
          final error = a<_Id>()..value = nullptr;
          final ok = trash(manager,
              sel('trashItemAtURL:resultingItemURL:error:'), url, now, error);
          out.add(ok
              ? RecycleResult(path,
                  moved: true,
                  now: now.value == nullptr
                      ? null
                      : text(send0(now.value, sel('path'))))
              : RecycleResult(path,
                  moved: false,
                  why: error.value == nullptr
                      ? 'The Mac did not move it to the Trash.'
                      : text(send0(error.value, sel('localizedDescription')))));
        }
        return out;
      } finally {
        pop(pool);
      }
    });
