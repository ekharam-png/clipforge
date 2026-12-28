// What the hand test of build 162 found in the editor's window.
import 'package:clipforge/ui/editor/preview_view.dart';
import 'package:clipforge/ui/editor/session.dart';
import 'package:clipforge/ui/format.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

EditorSession _session(WidgetTester tester) =>
    tester.widget<PreviewView>(find.byType(PreviewView)).session;

/// The headings of the side panel that do not show their whole text.
List<String> _cut(WidgetTester tester) {
  final out = <String>[];
  final sections = find.byWidgetPredicate((w) =>
      w.key is ValueKey<String> &&
      (w.key! as ValueKey<String>).value.startsWith('section-') &&
      !(w.key! as ValueKey<String>).value.startsWith('section-dot'));
  expect(sections, findsWidgets);
  for (final e in find
      .descendant(of: sections, matching: find.byType(RichText))
      .evaluate()) {
    final p = e.renderObject! as RenderParagraph;
    final text = p.text.toPlainText();
    if (p.text.style?.fontFamily == 'MaterialIcons') continue;
    // (what is set there may be shortened; the heading may not)
    if (p.textAlign == TextAlign.end) continue;
    if (p.didExceedMaxLines) out.add(text);
  }
  return out;
}

void main() {
  setUpAll(loadFonts);

  testWidgets('the headings of the side panel are whole at 1280x720',
      (tester) async {
    final fakes = await openEditor(tester, const Size(1280, 720));
    final s = _session(tester);
    for (final (kind, id) in [
      (ItemKind.clip, 'a'),
      (ItemKind.clip, 'b'),
      (ItemKind.audio, 'm1'),
      (ItemKind.title, 't1'),
    ]) {
      s.select(kind, id);
      await tester.pumpAndSettle();
      expect(_cut(tester), isEmpty, reason: '$kind $id');
      await fakes.screenshot(tester, 'zz-$id');
    }
    s.clearSelection();
    await tester.pumpAndSettle();
    expect(_cut(tester), isEmpty);
    await fakes.screenshot(tester, 'zz-none');
  });

  testWidgets('a Hebrew title reads from the right in the timeline',
      (tester) async {
    final p = sampleProject();
    await openEditor(tester, const Size(1280, 720),
        project: p.copyWith(titles: [p.titles.first.copyWith(text: 'שלום!')]));
    final label = find.descendant(
        of: find.byKey(const ValueKey('title-t1')), matching: find.text('שלום!'));
    expect(tester.widget<Text>(label.first).textDirection, TextDirection.rtl);
  });

  test('a freeze frame has a name for people', () {
    expect(fileName('/m/freeze_1b4e28ba-2fa1-11d2-883f-0016d3cca427.png'),
        'Freeze frame');
    expect(fileName('/m/freeze_beach.png'), 'freeze_beach.png');
    expect(fileName('/m/beach.mp4'), 'beach.mp4');
  });

  test('one chapter is one chapter', () {
    expect(countChapters(1), '1 chapter');
    expect(countChapters(3), '3 chapters');
  });
}
