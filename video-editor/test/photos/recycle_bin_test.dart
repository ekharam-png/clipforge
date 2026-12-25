// The REAL Recycle Bin (Windows) and Trash (Mac), with files this test
// makes in its own temporary folder and nothing else. Runs on the GitHub
// build machines; skipped on Linux, which the Photos page is not for.

import 'dart:convert';
import 'dart:io';

import 'package:clipforge/core/photos/photo_rejects.dart';
import 'package:clipforge/core/photos/photo_scan.dart';
import 'package:clipforge/media/photos/recycle_bin.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'photo_support.dart';

/// Puts files back from the Windows Recycle Bin, as "Restore" does: finds
/// them by the folder they came from (this test's own).
Future<int> restoreOnWindows(String folder) async {
  const script = r'''
$from = $env:CF_FROM
$bin = (New-Object -ComObject Shell.Application).Namespace(10)
$n = 0
foreach ($item in @($bin.Items())) {
  if ($item.ExtendedProperty("System.Recycle.DeletedFrom") -eq $from) {
    # Windows leaves endings it knows (.JPG) out of the name it shows.
    $name = $item.ExtendedProperty("System.ItemNameDisplay")
    $ending = [IO.Path]::GetExtension($item.Path)
    if (-not $name.EndsWith($ending, "OrdinalIgnoreCase")) { $name += $ending }
    Move-Item -LiteralPath $item.Path -Destination (Join-Path $from $name)
    $n++
  }
}
Write-Output "restored $n"
''';
  final encoded = base64.encode([
    for (final c in script.codeUnits) ...[c & 0xFF, c >> 8],
  ]);
  final r = await Process.run(
      'powershell', ['-NoProfile', '-EncodedCommand', encoded],
      environment: {'CF_FROM': folder});
  final m = RegExp(r'restored (\d+)').firstMatch('${r.stdout}');
  if (m == null) fail('restoring failed: ${r.stdout}\n${r.stderr}');
  return int.parse(m[1]!);
}

void main() {
  final real = Platform.isWindows || Platform.isMacOS;

  test('the real bin: moves exactly the listed files, and they can be '
      'restored', () async {
    // The long name: Windows hands out short ones (RUNNER~1) for temp.
    final tmp = Directory(Directory.systemTemp
        .createTempSync('cf bin ')
        .resolveSymbolicLinksSync());
    try {
      final dir = tmp.path;
      putPairs(dir, 3);
      put(dir, 'Свадьба חתונה 1.NEF', nefPhoto('letters'));
      put(dir, 'Свадьба חתונה 1.JPG', jpegPhoto('letters'));
      final seal = sealOf(dir);
      final photos = scanPhotos(dir).photos;
      final rejected = photos
          .where((f) => f.title == 'DSC_0002' || f.title.startsWith('Свадьба'))
          .toList();
      final files = filesToRecycle(rejected, RejectFiles.both);
      expect(files, hasLength(4));
      final bin = systemRecycleBin();
      expect(await bin.refusal(dir), isNull);
      expect(sealOf(dir), seal, reason: 'asking moves nothing');
      final results = await recyclePhotos(files, bin);
      expect([for (final r in results) if (!r.moved) r.why], isEmpty);
      final rest = {...seal};
      for (final f in files) {
        rest.remove(f.name);
      }
      expect(sealOf(dir), rest);
      if (Platform.isWindows) {
        expect(await restoreOnWindows(dir), 4);
      } else {
        for (final r in results) {
          expect(r.now, contains('Trash'));
          File(r.now!).renameSync(r.path);
        }
      }
      expect(sealOf(dir), seal, reason: 'restored, byte for byte');
    } finally {
      tmp.deleteSync(recursive: true);
    }
  }, skip: real ? false : 'Windows and Mac only');

  test('the real bin: a file that is open or gone is reported, not lost',
      () async {
    final tmp = Directory(Directory.systemTemp
        .createTempSync('cf bin ')
        .resolveSymbolicLinksSync());
    try {
      final good = put(tmp.path, 'good.jpg', [1, 2, 3]);
      final gone = p.join(tmp.path, 'gone.jpg');
      final results = await systemRecycleBin().move([gone, good.path]);
      final byPath = {for (final r in results) r.path: r};
      expect(byPath[gone]!.moved, isFalse);
      expect(byPath[gone]!.why, isNotEmpty);
      expect(byPath[good.path]!.moved, isTrue);
      if (Platform.isWindows) expect(await restoreOnWindows(tmp.path), 1);
      if (Platform.isMacOS) File(byPath[good.path]!.now!).deleteSync();
    } finally {
      tmp.deleteSync(recursive: true);
    }
  }, skip: real ? false : 'Windows and Mac only');

  test('Windows: a drive without a Recycle Bin is refused, with the reason',
      () {
    expect(WindowsRecycleBin.refusalForDriveType(3), isNull);
    for (final type in [0, 1, 2, 4, 5, 6]) {
      expect(WindowsRecycleBin.refusalForDriveType(type),
          contains('Nothing was moved'));
    }
  });

  test('Linux: refused', () async {
    expect(await NoRecycleBin().refusal('/'), isNotNull);
    expect((await NoRecycleBin().move(['/x'])).single.moved, isFalse);
  });
}
