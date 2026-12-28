import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/links.dart' show kAppName;
import '../about.dart';
import '../app_settings.dart';
import '../claude/claude_helper.dart';
import '../claude/connect_claude.dart';
import '../feedback/feedback_screen.dart';
import '../help/help_screen.dart';
import '../help/whats_new.dart' show kWhatsNewId;
import '../../media/photos/photo_save.dart' show PhotoSize;
import '../photos/photo_cache_button.dart';
import '../photos/photo_mark.dart' show kPhotoMarkLength;
import '../photos/photo_save_dialog.dart' show kSaveSizes, savedPhotoSize;
import '../photos/photo_session.dart' show photosSupportedProvider;
import '../theme.dart';
import '../update/update_controller.dart';
import '../update/update_ui.dart';

// The ONE Settings page (1.15). Computers: File > Settings… (Ctrl/Cmd+,),
// a window; phones: the three dots on the start page and the editor's
// project menu, a page. Every switch here is the app's setting itself
// (AppSettings over AppPrefs, and the update controller for the automatic
// check), so the View menu and this page can never disagree.

/// True on Android and iOS (the phone-only settings are shown).
bool get settingsOnPhone =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

/// How many Settings pages are on screen (0 or 1).
int _settingsShown = 0;

/// Opens Settings: a window on a wide screen, a page on a phone. A second
/// request while it is open does nothing.
Future<void> openSettings(BuildContext context) async {
  if (_settingsShown > 0) return;
  {
    if (MediaQuery.sizeOf(context).width >= 700) {
      await showDialog<void>(
        context: context,
        builder: (dialog) => Dialog(
          key: const ValueKey('settings-dialog'),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560, maxHeight: 720),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 16, 12, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text('Settings',
                            style: Theme.of(dialog).textTheme.titleLarge),
                      ),
                      IconButton(
                        tooltip: 'Close',
                        icon: const Icon(Icons.close, semanticLabel: 'Close'),
                        onPressed: () => Navigator.of(dialog).pop(),
                      ),
                    ],
                  ),
                ),
                const Flexible(
                  child: SingleChildScrollView(
                    padding: EdgeInsets.fromLTRB(24, 0, 24, 20),
                    child: SettingsBody(),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    } else {
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          key: const ValueKey('settings-page'),
          appBar: AppBar(title: const Text('Settings')),
          body: const SafeArea(
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 24),
              child: SettingsBody(),
            ),
          ),
        ),
      ));
    }
  }
}

/// The sections of Settings.
class SettingsBody extends ConsumerStatefulWidget {
  const SettingsBody({super.key});

  @override
  ConsumerState<SettingsBody> createState() => _SettingsBodyState();
}

class _SettingsBodyState extends ConsumerState<SettingsBody> {
  int? _hidden;
  ClaudeHelperState? _claude;

  @override
  void initState() {
    super.initState();
    _settingsShown++;
    _refresh();
  }

  @override
  void dispose() {
    _settingsShown--;
    super.dispose();
  }

  Future<void> _refresh() async {
    final settings = ref.read(appSettingsProvider);
    await settings.load();
    final hidden = await settings.hiddenHints();
    ClaudeHelperState? claude;
    try {
      claude = await ref.read(claudeHelperProvider).state();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _hidden = hidden.length;
      _claude = claude;
    });
  }

  void _say(String message) {
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(appSettingsProvider);
    final updates = ref.watch(updateControllerProvider);
    final claude = ref.watch(claudeHelperProvider);
    final phone = settingsOnPhone;
    const dim = TextStyle(color: AppColors.textDim, fontSize: 12);
    Widget heading(String text) => Padding(
          padding: const EdgeInsets.only(top: 20, bottom: 2),
          child: Text(text, style: Theme.of(context).textTheme.titleSmall),
        );
    Widget small(String text) => Padding(
          padding: const EdgeInsets.only(top: 14),
          child: Text(text, style: Theme.of(context).textTheme.labelLarge),
        );
    Widget toggle(String key, String title, String subtitle, bool value,
            ValueChanged<bool> onChanged, {String? articleId}) =>
        SwitchListTile(
          key: ValueKey(key),
          contentPadding: EdgeInsets.zero,
          title: articleId == null
              ? Text(title)
              : LabelWithHint(title, articleId: articleId),
          subtitle: Text(subtitle, style: dim),
          value: value,
          onChanged: onChanged,
        );
    return ListenableBuilder(
      listenable: Listenable.merge([settings, updates]),
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          heading('General'),
          toggle(
              'settings-suggestions',
              'Show suggestions',
              'One quiet line with a tip when ClipForge sees something it '
                  'can help with. Never while the video plays.',
              settings.suggestions,
              settings.setSuggestions,
              articleId: 'suggestions'),
          toggle(
              'settings-tips',
              'Show a tip on the start page',
              'One line about something that is easy to miss, a new one '
                  'each day.',
              settings.tips,
              settings.setTips),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              key: const ValueKey('settings-show-hidden'),
              onPressed: (_hidden ?? 0) == 0
                  ? null
                  : () async {
                      final n = await settings.showHiddenHintsAgain();
                      if (!mounted) return;
                      setState(() => _hidden = 0);
                      _say(n == 1
                          ? 'One suggestion can show again.'
                          : '$n suggestions can show again.');
                    },
              child: Text((_hidden ?? 0) == 0
                  ? 'Show hidden suggestions again (none hidden)'
                  : 'Show hidden suggestions again ($_hidden)'),
            ),
          ),
          toggle(
              'settings-auto-updates',
              'Check for updates automatically',
              'Once a day, quietly. Nothing is installed without asking.',
              updates.autoCheck,
              updates.setAutoCheck),
          if (updates.testBuildsSupported)
            toggle(
                'settings-test-builds',
                'Also offer test builds',
                'Newer versions that are still being tried out. They can '
                    'have faults. Off: only finished versions.',
                updates.testBuilds,
                updates.setTestBuilds),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              key: const ValueKey('settings-check-now'),
              onPressed: () => checkForUpdatesNow(context),
              child: const Text('Check now'),
            ),
          ),
          const VersionLine(
              padding: EdgeInsets.only(top: 8, bottom: 2),
              textAlign: TextAlign.left),
          if (claude.supported) ...[
            small('Claude'),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Text(
                key: const ValueKey('settings-claude-status'),
                _claude == null
                    ? 'Checking…'
                    : _claude!.problem != null
                        ? 'The helper for Claude could not be put in place: '
                            '${_claude!.problem}'
                        : _claude!.installed
                            ? 'The helper for Claude is on this computer. '
                                '"Connect…" shows whether Claude uses it.'
                            : 'The helper for Claude is not on this computer '
                                'yet.',
                style: dim,
              ),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton(
                key: const ValueKey('settings-connect-claude'),
                onPressed: () => openConnectClaude(context),
                child: const Text('Connect…'),
              ),
            ),
          ],
          small('About'),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton(
                key: const ValueKey('settings-about'),
                onPressed: () => showAboutClipForge(context),
                child: const Text('About ClipForge'),
              ),
              OutlinedButton(
                key: const ValueKey('settings-copy-version'),
                onPressed: () => copyVersionInfo(context),
                child: const Text('Copy version info'),
              ),
              OutlinedButton(
                key: const ValueKey('settings-whats-new'),
                onPressed: () => openHelp(context, articleId: kWhatsNewId),
                child: const Text("What's new"),
              ),
              OutlinedButton(
                key: const ValueKey('settings-send-feedback'),
                onPressed: () => openFeedback(context),
                child: const Text('Send feedback'),
              ),
              OutlinedButton(
                key: const ValueKey('settings-licences'),
                onPressed: () => showLicensePage(
                    context: context, applicationName: kAppName),
                child: const Text('Licences'),
              ),
            ],
          ),
          if (ref.watch(photosSupportedProvider)) ...[
            heading('Photos'),
            const _PhotoCopies(),
            toggle(
                'settings-photos',
                'Show Photos on the start page',
                'Choose the best pictures of a shoot and edit them. Your '
                    'original photos are never changed.',
                settings.photos,
                settings.setPhotos,
                articleId: 'photos'),
            const PhotoCacheButton(),
          ],
          heading('Videos'),
          toggle(
              'settings-snapping',
              'Snap to playhead and edges',
              'What you drag on the timeline stops at the playhead and at '
                  'the edges of clips, sounds and titles.',
              settings.snapping,
              settings.setSnapping,
              articleId: 'snapping'),
          toggle(
              'settings-sound-waves',
              'Show sound waves',
              'The sound drawn on the timeline, and who is speaking. Turn '
                  'off on a slow device.',
              settings.soundWaves,
              settings.setSoundWaves,
              articleId: 'who-is-speaking'),
          if (!phone)
            toggle(
                'settings-side-panel',
                'Show the side panel',
                'The settings at the right of the editor. Hidden, the '
                    'picture gets the room; View > Show the side panel '
                    'brings it back.',
                settings.sidePanel,
                settings.setSidePanel),
          if (phone)
            toggle(
                'settings-smooth-preview',
                'Smooth preview',
                'Lighter video decoding while editing; the preview may look '
                    'a little softer. Exports are not affected.',
                settings.smoothPreview,
                settings.setSmoothPreview,
                articleId: 'phone-speed'),
          if (!phone) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                const Expanded(child: Text('Text window')),
                SegmentedButton<bool>(
                  key: const ValueKey('settings-text-dock'),
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: false, label: Text('At the right')),
                    ButtonSegment(value: true, label: Text('Below')),
                  ],
                  selected: {settings.textBelow},
                  onSelectionChanged: (v) => settings.setTextBelow(v.first),
                ),
              ],
            ),
          ],
          toggle(
              'settings-graphics-card',
              'Use graphics card (faster)',
              'Remembered between exports. Usually several times quicker; '
                  'if a video ever looks wrong, turn this off.',
              settings.graphicsCard,
              settings.setGraphicsCard,
              articleId: 'graphics-card'),
        ],
      ),
    );
  }
}

/// How new copies of photos are saved: their size, and the user's name in
/// the corner. The originals never get either.
class _PhotoCopies extends ConsumerStatefulWidget {
  const _PhotoCopies();

  @override
  ConsumerState<_PhotoCopies> createState() => _PhotoCopiesState();
}

class _PhotoCopiesState extends ConsumerState<_PhotoCopies> {
  late final _name =
      TextEditingController(text: ref.read(appSettingsProvider).photoMark);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(appSettingsProvider);
    // It may have been read from the disk after this was made.
    if (_name.text.isEmpty && settings.photoMark.isNotEmpty) {
      _name.text = settings.photoMark;
    }
    const dim = TextStyle(color: AppColors.textDim, fontSize: 12);
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 6),
          Row(
            children: [
              const Expanded(child: Text('Save new copies in')),
              SegmentedButton<PhotoSize>(
                key: const ValueKey('settings-photo-size'),
                showSelectedIcon: false,
                segments: [
                  for (final (size, what) in kSaveSizes)
                    ButtonSegment(
                        value: size, label: Text(size.label), tooltip: what),
                ],
                selected: {savedPhotoSize(settings)},
                onSelectionChanged: (v) =>
                    settings.setPhotoSize(v.single.name),
              ),
            ],
          ),
          const Padding(
            padding: EdgeInsets.only(top: 2, bottom: 10),
            child: Text(
                'Social media: at most 2048 pixels. Full size: every pixel. '
                'You are asked each time; this is what is ticked.',
                style: dim),
          ),
          TextField(
            key: const ValueKey('settings-photo-mark'),
            controller: _name,
            maxLength: kPhotoMarkLength,
            decoration: const InputDecoration(
              labelText: 'Your name on saved copies',
              hintText: '© Your name',
              counterText: '',
              isDense: true,
              border: OutlineInputBorder(),
            ),
            onChanged: settings.setPhotoMark,
          ),
          SwitchListTile(
            key: const ValueKey('settings-photo-mark-on'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Write it in the corner'),
            subtitle: const Text(
                'Small and white, at the bottom right of the new JPEG. '
                'Never on the original.',
                style: dim),
            value: settings.photoMarkOn,
            onChanged: settings.photoMark.trim().isEmpty
                ? null
                : settings.setPhotoMarkOn,
          ),
        ],
      ),
    );
  }
}
