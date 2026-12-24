// The real app, stopped by force in the middle of saving marks. Run by
// tool/photos/kill_app.sh, which stops it and then asks for the check.

import 'dart:io';

import 'package:clipforge/core/build_info.dart';
import 'package:clipforge/ui/app_prefs.dart';
import 'package:clipforge/ui/photos/photos_screen.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../test/photos/photo_support.dart';
import 'photos_support.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  final root = env('PHOTOS_KILL', '');

  testWidgets('marks again and again, or checks what is left', (t) async {
    final shoot = p.join(root, 'shoot');
    final said = File(p.join(root, 'saved.txt'));
    final again = said.existsSync();
    if (!again) putPairs(shoot, 12);
    final prefs = MemoryAppPrefs.settled(BuildInfo.current.version)
      ..flags.add('photosOn');
    await t.pumpWidget(photosApp(
        root: root, prefs: prefs, bin: FolderBin(p.join(root, 'bin')),
        folders: NextFolder()..next = shoot));
    Future<void> until(bool Function() ok) async {
      final end = DateTime.now().add(const Duration(seconds: 30));
      while (!ok()) {
        if (DateTime.now().isAfter(end)) fail('waited too long');
        await t.pump(const Duration(milliseconds: 10));
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }

    await until(() => find.byKey(const ValueKey('start-photos')).evaluate().isNotEmpty);
    await t.tap(find.byKey(const ValueKey('start-photos')));
    PhotosScreenState page() => t.state<PhotosScreenState>(find.byType(PhotosScreen));
    await until(() => find.byType(PhotosScreen).evaluate().isNotEmpty &&
        page().session != null);
    final s = page().session!;
    if (!again) await s.openFolder(shoot);
    await until(() => s.photos.length == 12 && !s.scanning);

    // Every photo has the keyword "round <n>" of the last whole round.
    int round() => s.marker.keywords
        .map((k) => int.parse(k.split(' ').last))
        .fold(0, (a, b) => a > b ? a : b);
    if (again) {
      final last = int.parse(said.readAsStringSync().trim().split('\n').last);
      final marks = {for (final f in s.photos) s.marksOf(f)};
      debugPrint('PHOTOS: saved for sure: $last, opened with: ${round()}, '
          'note: ${s.note}');
      expect(round(), greaterThanOrEqualTo(last));
      expect(marks, hasLength(1), reason: 'a whole step, not a part of one');
      expect(s.note, isNull);
    }
    File(p.join(root, 'ready.txt')).writeAsStringSync('$pid');
    if (Platform.environment['PHOTOS_KILL_CHECK'] == '1') return;
    for (var n = round() + 1;; n++) {
      s.selectAll();
      await s.mark(s.photos, 'round', (m) => m.withKeywords({'round $n'}));
      await t.sendKeyEvent(LogicalKeyboardKey('${n % 6}'.codeUnitAt(0)));
      await t.pump();
      if (n % 5 == 0) {
        await s.finish();
        said.writeAsStringSync('$n\n', mode: FileMode.append, flush: true);
      }
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}
