import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app_prefs.dart';

// The app's settings as one live object (1.15): the Settings page, the
// View menu, the editor and the Export window all read and write here, so
// a switch changed in one place shows in every other at once. Everything
// is stored through [AppPrefs] (settings.json).

/// [AppPrefs.flag] that turns "Use graphics card" off (on by default; the
/// Export window and Settings > Export).
const String kGraphicsCardOffFlag = 'graphicsCardOff';

/// [AppPrefs.flag] that turns the suggestions off (Settings > Suggestions).
const String kSuggestionsOffFlag = 'suggestionsOff';

/// [AppPrefs.text]: the names of the suggestions that were turned off with
/// "Don't show again" (comma separated), so that Settings can turn them
/// back on. Each one also has its own flag, `hint.<id>.off`.
const String kHintsOffListText = 'hintsOff';

/// [AppPrefs.flag] that turns the tips on the start page off (Settings >
/// Suggestions, and "Don't show tips" next to a tip).
const String kTipsOffFlag = 'tipsOff';

/// [AppPrefs.flag]: the editor's side panel is hidden (View > Show the
/// side panel).
const String kSidePanelOffFlag = 'sidePanelOff';

/// [AppPrefs.text]: the sections of the side panel the user opened or
/// closed, as "id=1,id=0" (1 open). A section that is not listed has its
/// default (kSectionsOpenByDefault, editor/panel_sections.dart).
const String kPanelSectionsText = 'panelSections';

/// [AppPrefs.flag]: the line "Move ClipForge to the Applications folder"
/// was closed (Macs).
const String kMoveToApplicationsSeenFlag = 'moveToApplicationsSeen';

/// [AppPrefs.flag]: the Text window was opened at least once.
const String kTextOpenedFlag = 'textOpened';

/// [AppPrefs.flag]: the "What moved in 1.15" note was shown (or is not
/// needed: a first install).
const String kWhatMovedSeenFlag = 'whatMoved115Seen';

/// The 1.17 note "Two keys changed" (I / O) was shown, or not needed.
const String kKeysMovedSeenFlag = 'keysMoved117Seen';

/// [AppPrefs.flag]: an export was started at least once.
const String kExportedOnceFlag = 'exportedOnce';

/// [AppPrefs.text]: the version whose "Updated to X" line was dismissed.
const String kUpdatedLineSeenText = 'updatedLineSeen';

/// [AppPrefs.text]: the version that ran last (to notice an update that
/// was installed by hand).
const String kLastRunVersionText = 'lastRunVersion';

/// [AppPrefs.flag] that turns the Photos page off (Settings > Photos). On
/// unless it is there; Windows and Macs only.
const String kPhotosOffFlag = 'photosOff';

/// [AppPrefs.text]: see [AppSettings.recent].
const String kRecentShownText = 'recentShown';

/// [AppPrefs.text]: see [AppSettings.photoSize], [AppSettings.photoMark] and
/// [AppSettings.exportTo].
const String kPhotoSizeText = 'photoSize';
const String kPhotoMarkText = 'photoMark';
const String kExportToText = 'exportTo';

/// The name for saved photos is written down, but not used now.
const String kPhotoMarkOffFlag = 'photoMarkOff';

/// `hint.<id>.off`: the suggestion [id] is never shown again.
String hintOffFlag(String id) => 'hint.$id.off';

/// `hint.<id>.<projectId>`: the suggestion [id] was shown or closed for
/// this project.
String hintProjectFlag(String id, String projectId) => 'hint.$id.$projectId';

/// The settings that are switches or choices. Reading is synchronous once
/// [load] has finished (before that: the defaults).
class AppSettings extends ChangeNotifier {
  AppSettings(this.prefs);

  final AppPrefs prefs;
  bool _loaded = false;
  Future<void>? _loading;

  bool get loaded => _loaded;

  bool _snapping = true;
  bool _soundWaves = true;
  bool _smoothPreview = true;
  bool _textBelow = false;
  bool _graphicsCard = true;
  bool _suggestions = true;
  bool _tips = true;
  bool _sidePanel = true;
  bool _photos = true;
  String _recent = 'all';
  String _photoSize = '', _photoMark = '', _exportTo = '';
  bool _photoMarkOn = true;
  final Map<String, bool> _sections = {};

  /// The Photos page is on the start page.
  bool get photos => _photos;

  Future<void> setPhotos(bool on) async {
    if (_photos == on) return;
    _photos = on;
    notifyListeners();
    try {
      await (on
          ? prefs.clearFlag(kPhotosOffFlag)
          : prefs.setFlag(kPhotosOffFlag));
    } catch (_) {
      // Kept for this run at least.
    }
  }

  /// What the Recent list of the start page shows: all, videos, photos.
  String get recent => _recent;

  Future<void> setRecent(String shown) async {
    if (_recent == shown) return;
    _recent = shown;
    notifyListeners();
    try {
      await prefs.setText(kRecentShownText, shown);
    } catch (_) {}
  }

  Future<void> _keepText(String name, String value) async {
    notifyListeners();
    try {
      await prefs.setText(name, value);
    } catch (_) {
      // Kept for this run at least.
    }
  }

  /// The size new copies of photos are saved in: the name of a PhotoSize,
  /// the one that was chosen last. Empty: never chosen.
  String get photoSize => _photoSize;
  Future<void> setPhotoSize(String size) async {
    if (_photoSize == size) return;
    _photoSize = size;
    await _keepText(kPhotoSizeText, size);
  }

  /// The user's name as it is written on saved copies of photos, and
  /// whether it is. Never on an original.
  String get photoMark => _photoMark;
  bool get photoMarkOn => _photoMarkOn && _photoMark.trim().isNotEmpty;
  Future<void> setPhotoMark(String text) async {
    if (_photoMark == text) return;
    _photoMark = text;
    await _keepText(kPhotoMarkText, text);
  }

  Future<void> setPhotoMarkOn(bool on) async {
    if (_photoMarkOn == on) return;
    _photoMarkOn = on;
    notifyListeners();
    try {
      await (on
          ? prefs.clearFlag(kPhotoMarkOffFlag)
          : prefs.setFlag(kPhotoMarkOffFlag));
    } catch (_) {}
  }

  /// Where the last video went, as the Export window writes it down. Empty:
  /// nothing was exported yet.
  String get exportTo => _exportTo;
  Future<void> setExportTo(String choice) async {
    if (_exportTo == choice) return;
    _exportTo = choice;
    await _keepText(kExportToText, choice);
  }

  /// One tip on the start page.
  bool get tips => _tips;

  /// The editor's side panel is shown (wide windows).
  bool get sidePanel => _sidePanel;

  /// Whether the section [id] of the side panel is open; [byDefault]
  /// until the user opened or closed it.
  bool sectionOpen(String id, {required bool byDefault}) =>
      _sections[id] ?? byDefault;

  Future<void> setSectionOpen(String id, bool open) async {
    if (_sections[id] == open) return;
    _sections[id] = open;
    notifyListeners();
    try {
      await prefs.setText(
          kPanelSectionsText,
          [
            for (final e in _sections.entries) '${e.key}=${e.value ? 1 : 0}',
          ].join(','));
    } catch (_) {}
  }

  Future<void> setTips(bool on) async {
    if (_tips == on) return;
    _tips = on;
    notifyListeners();
    await _store(kTipsOffFlag, on);
  }

  Future<void> setSidePanel(bool on) async {
    if (_sidePanel == on) return;
    _sidePanel = on;
    notifyListeners();
    await _store(kSidePanelOffFlag, on);
  }

  /// Timeline snapping (View > Snap to playhead and edges).
  bool get snapping => _snapping;

  /// View > Show sound waves.
  bool get soundWaves => _soundWaves;

  /// Phones: lighter preview decoding.
  bool get smoothPreview => _smoothPreview;

  /// The Text window sits under the preview instead of at the right.
  bool get textBelow => _textBelow;

  /// Export: use the graphics card when one works.
  bool get graphicsCard => _graphicsCard;

  /// Suggestions are shown.
  bool get suggestions => _suggestions;

  /// Reads everything once; later calls return the same future.
  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      _snapping = !await prefs.flag(kSnappingOffFlag);
      _soundWaves = !await prefs.flag(kSoundWavesOffFlag);
      _smoothPreview = !await prefs.flag(kSmoothPreviewOffFlag);
      _textBelow = await prefs.text(kTextDockText) == 'below';
      _graphicsCard = !await prefs.flag(kGraphicsCardOffFlag);
      _suggestions = !await prefs.flag(kSuggestionsOffFlag);
      _tips = !await prefs.flag(kTipsOffFlag);
      _sidePanel = !await prefs.flag(kSidePanelOffFlag);
      _photos = !await prefs.flag(kPhotosOffFlag);
      _recent = await prefs.text(kRecentShownText) ?? 'all';
      _photoSize = await prefs.text(kPhotoSizeText) ?? '';
      _photoMark = await prefs.text(kPhotoMarkText) ?? '';
      _photoMarkOn = !await prefs.flag(kPhotoMarkOffFlag);
      _exportTo = await prefs.text(kExportToText) ?? '';
      for (final part
          in (await prefs.text(kPanelSectionsText) ?? '').split(',')) {
        final i = part.lastIndexOf('=');
        if (i <= 0) continue;
        // What was changed while this was loading wins.
        _sections.putIfAbsent(
            part.substring(0, i), () => part.substring(i + 1) == '1');
      }
    } catch (_) {
      // Unreadable settings: the defaults.
    }
    _loaded = true;
    notifyListeners();
  }

  Future<void> _store(String offFlag, bool on) async {
    try {
      await (on ? prefs.clearFlag(offFlag) : prefs.setFlag(offFlag));
    } catch (_) {
      // Kept for this run at least.
    }
  }

  Future<void> setSnapping(bool on) async {
    if (_snapping == on) return;
    _snapping = on;
    notifyListeners();
    await _store(kSnappingOffFlag, on);
  }

  Future<void> setSoundWaves(bool on) async {
    if (_soundWaves == on) return;
    _soundWaves = on;
    notifyListeners();
    await _store(kSoundWavesOffFlag, on);
  }

  Future<void> setSmoothPreview(bool on) async {
    if (_smoothPreview == on) return;
    _smoothPreview = on;
    notifyListeners();
    await _store(kSmoothPreviewOffFlag, on);
  }

  Future<void> setTextBelow(bool below) async {
    if (_textBelow == below) return;
    _textBelow = below;
    notifyListeners();
    try {
      await prefs.setText(kTextDockText, below ? 'below' : 'right');
    } catch (_) {}
  }

  Future<void> setGraphicsCard(bool on) async {
    if (_graphicsCard == on) return;
    _graphicsCard = on;
    notifyListeners();
    await _store(kGraphicsCardOffFlag, on);
  }

  Future<void> setSuggestions(bool on) async {
    if (_suggestions == on) return;
    _suggestions = on;
    notifyListeners();
    await _store(kSuggestionsOffFlag, on);
  }

  /// The suggestions turned off with "Don't show again".
  Future<List<String>> hiddenHints() async {
    try {
      final list = await prefs.text(kHintsOffListText) ?? '';
      return [
        for (final id in list.split(','))
          if (id.isNotEmpty) id,
      ];
    } catch (_) {
      return const [];
    }
  }

  /// "Don't show again" for the suggestion [id].
  Future<void> hideHint(String id) async {
    try {
      await prefs.setFlag(hintOffFlag(id));
      final hidden = await hiddenHints();
      if (!hidden.contains(id)) {
        await prefs.setText(kHintsOffListText, [...hidden, id].join(','));
      }
    } catch (_) {}
    notifyListeners();
  }

  /// "Show hidden suggestions again": every "Don't show again" is undone.
  /// (What was closed for one project stays closed for that project.)
  Future<int> showHiddenHintsAgain() async {
    final hidden = await hiddenHints();
    try {
      for (final id in hidden) {
        await prefs.clearFlag(hintOffFlag(id));
      }
      await prefs.setText(kHintsOffListText, null);
    } catch (_) {}
    notifyListeners();
    return hidden.length;
  }
}

/// The one [AppSettings] of the app (over [appPrefsProvider]).
final appSettingsProvider = Provider<AppSettings>((ref) {
  final settings = AppSettings(ref.watch(appPrefsProvider))..load();
  ref.onDispose(settings.dispose);
  return settings;
});
