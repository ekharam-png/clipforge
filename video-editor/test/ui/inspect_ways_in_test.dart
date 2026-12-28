// The ways in to "Inspect my video for Instagram" on a phone (390 wide),
// from an open project with nothing selected, and how many taps each one
// takes. Scrolling is not a tap. A tap only counts when the thing can be
// hit where it is.
import 'package:clipforge/core/model/project.dart';
import 'package:clipforge/ui/app_settings.dart';
import 'package:clipforge/ui/editor/editor_screen.dart';
import 'package:clipforge/ui/editor/preview_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fakes.dart';

Project _video(int ms) => Project(
      id: 'p1',
      name: 'Ski day',
      createdAt: DateTime(2026, 11, 1),
      updatedAt: DateTime(2026, 11, 2),
      clips: [
        Clip(
            id: 'a',
            type: ClipType.video,
            path: '/media/talk.mp4',
            sourceDurationMs: ms,
            inMs: 0,
            outMs: ms,
            width: 1920,
            height: 1080),
      ],
    );

void main() {
  setUpAll(loadFonts);

  late List<String> taps;
  var scrolled = 0;

  /// Taps what [finder] finds and writes down [label]. Brings it into
  /// sight first when it is not (counted in [scrolled], not as a tap).
  Future<void> tap(WidgetTester tester, Finder finder, String label) async {
    expect(finder, findsOneWidget, reason: label);
    if (finder.hitTestable().evaluate().isEmpty) {
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      scrolled++;
    }
    expect(finder.hitTestable(), findsOneWidget, reason: label);
    await tester.tap(finder);
    await tester.pumpAndSettle();
    taps.add(label);
  }

  Finder key(String k) => find.byKey(ValueKey(k));

  Future<Fakes> open(WidgetTester tester,
      {int ms = 95000, bool suggestions = false, String? lastExport}) async {
    taps = [];
    scrolled = 0;
    useScreen(tester, phone);
    final f = Fakes(projects: [_video(ms)], missing: const {});
    f.files.desktop = false;
    if (suggestions) f.prefs.flags.remove(kSuggestionsOffFlag);
    if (lastExport != null) f.prefs.texts[kExportToText] = lastExport;
    await tester.pumpWidget(f.app(const EditorScreen(projectId: 'p1')));
    await tester.pumpAndSettle();
    return f;
  }

  void expectWindow(WidgetTester tester) {
    expect(tester.widget<Text>(key('parts-title')).data,
        'Inspect my video for Instagram');
    expect(tester.takeException(), isNull);
  }

  testWidgets('(a) More: 2 taps', (tester) async {
    await open(tester);
    await tap(tester, key('tool-more'), 'More');
    expect(find.text('Inspect my video for Instagram'), findsOneWidget);
    await tap(tester, key('more-inspectInstagram'),
        'Inspect my video for Instagram');
    expectWindow(tester);
    expect(taps, ['More', 'Inspect my video for Instagram']);
    // ignore: avoid_print
    print('WAYS IN (a): $taps, brought into sight by scrolling: $scrolled');
  });

  testWidgets('(a) More with a clip selected does not have it',
      (tester) async {
    await open(tester);
    tester
        .widget<PreviewView>(find.byType(PreviewView))
        .session
        .selectClipAndShow('a');
    await tester.pumpAndSettle();
    await tap(tester, key('tool-more'), 'More');
    expect(key('more-inspectInstagram'), findsNothing);
  });

  testWidgets('(b) the Project menu at the top does not have it',
      (tester) async {
    await open(tester);
    await tap(tester, key('project-menu'), 'Project');
    expect(find.textContaining('Instagram'), findsNothing);
    expect(find.textContaining('Inspect'), findsNothing);
    expect(find.text('Publishing notes'), findsOneWidget);
  });

  for (final (id, label) in [
    ('instagram', 'Instagram post'),
    ('shorts', 'Shorts / Reels / TikTok'),
    ('whatsapp', 'WhatsApp / Telegram'),
  ]) {
    testWidgets('(c) Export, $label, the button: 3 taps the first time',
        (tester) async {
      await open(tester);
      await tap(tester, find.widgetWithText(FilledButton, 'Export'), 'Export');
      // 1.19.0: nothing is chosen the first time, so no button yet.
      expect(key('export-inspect-instagram'), findsNothing);
      final chip = key('export-dest-$id');
      expect(find.descendant(of: chip, matching: find.text(label)),
          findsOneWidget);
      await tap(tester, chip, label);
      await tap(tester, key('export-inspect-instagram'),
          'Inspect my video for Instagram');
      expectWindow(tester);
      expect(taps, ['Export', label, 'Inspect my video for Instagram']);
      // ignore: avoid_print
      print('WAYS IN (c) $id: $taps, brought into sight by scrolling: '
          '$scrolled');
    });

    testWidgets('(c) Export, $label remembered from last time: 2 taps',
        (tester) async {
      await open(tester, lastExport: id);
      await tap(tester, find.widgetWithText(FilledButton, 'Export'), 'Export');
      await tap(tester, key('export-inspect-instagram'),
          'Inspect my video for Instagram');
      expectWindow(tester);
      expect(taps, ['Export', 'Inspect my video for Instagram']);
      // ignore: avoid_print
      print('WAYS IN (c) $id remembered: $taps, brought into sight by '
          'scrolling: $scrolled');
    });
  }

  testWidgets('(c) no button for the other destinations', (tester) async {
    await open(tester);
    await tap(tester, find.widgetWithText(FilledButton, 'Export'), 'Export');
    for (final id in ['youtube', 'facebook', 'podcast', 'custom']) {
      if (key('export-dest-$id').evaluate().isEmpty) continue;
      await tap(tester, key('export-dest-$id'), id);
      expect(key('export-inspect-instagram'), findsNothing, reason: id);
      expect(key('export-parts-note'), findsNothing, reason: id);
    }
  });

  testWidgets('(d) the suggestion line: Instagram and over a minute; 3 taps',
      (tester) async {
    await open(tester, suggestions: true);
    await tap(tester, find.widgetWithText(FilledButton, 'Export'), 'Export');
    expect(key('export-parts-note'), findsNothing);
    await tap(tester, key('export-dest-instagram'), 'Instagram post');
    expect(key('export-parts-note'), findsOneWidget);
    // The button is inside the line, once.
    expect(
        find.descendant(
            of: key('export-parts-note'),
            matching: key('export-inspect-instagram')),
        findsOneWidget);
    await tap(tester, key('export-inspect-instagram'),
        'Inspect my video for Instagram');
    expectWindow(tester);
    expect(taps,
        ['Export', 'Instagram post', 'Inspect my video for Instagram']);
    // ignore: avoid_print
    print('WAYS IN (d): $taps, brought into sight by scrolling: $scrolled');
  });

  testWidgets('(d) no line for Shorts or WhatsApp, or a video under a minute',
      (tester) async {
    await open(tester, suggestions: true);
    await tap(tester, find.widgetWithText(FilledButton, 'Export'), 'Export');
    for (final id in ['shorts', 'whatsapp']) {
      await tap(tester, key('export-dest-$id'), id);
      expect(key('export-parts-note'), findsNothing, reason: id);
      expect(key('export-inspect-instagram'), findsOneWidget, reason: id);
    }
    await tester.pumpWidget(const SizedBox());
    await open(tester, ms: 40000, suggestions: true);
    await tap(tester, find.widgetWithText(FilledButton, 'Export'), 'Export');
    await tap(tester, key('export-dest-instagram'), 'Instagram');
    expect(key('export-parts-note'), findsNothing);
    expect(key('export-inspect-instagram'), findsOneWidget);
  });
}
