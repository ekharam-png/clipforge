// What the hand test of build 165 found.
import 'dart:io';

import 'package:clipforge/ui/help/whats_new.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';
import 'v117_part_ui_test.dart' show key, sessionOf;

void main() {
  setUpAll(loadFonts);

  testWidgets('what was done to a part is said for a moment, not for good',
      (tester) async {
    await openEditor(tester, const Size(1280, 720));
    sessionOf(tester).setPart(1000, 3000);
    await tester.pumpAndSettle();
    await tester.tap(key('part-partSpeed'));
    await tester.pumpAndSettle();
    await tester.tap(key('part-speed-go'));
    await tester.pumpAndSettle();
    expect(find.textContaining('This part now plays at'), findsOneWidget);
    expect(find.widgetWithText(SnackBarAction, 'Undo'), findsOneWidget);
    await tester.pump(const Duration(seconds: 7));
    await tester.pumpAndSettle();
    expect(find.textContaining('This part now plays at'), findsNothing);
  });

  test('no message with a button stays for good', () {
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      final parts = f.readAsStringSync().split(RegExp(r'\bSnackBar\('));
      for (final part in parts.skip(1)) {
        if (!part.contains('SnackBarAction(')) continue;
        final own = part.substring(0, part.indexOf('SnackBarAction('));
        expect(own, contains('persist: false'), reason: f.path);
      }
    }
  });

  test("What's new names no test build number: it would soon be old", () {
    final text = File('CHANGELOG.md').readAsStringSync();
    final next = text.substring(0, text.indexOf('\n## 1.18.0'));
    expect(RegExp(r'build \d+').allMatches(next), isEmpty);
    // On a release the section has its number instead of "Next version".
    if (nextVersion(text) case final n?) expect(next, contains(n.title));
  });
}
