// What the runs of the real Photos page share: the whole app with its data
// in a folder of the run, never the user's.

import 'dart:io';

import 'package:clipforge/core/build_info.dart';
import 'package:clipforge/core/photos/photo_rejects.dart';
import 'package:clipforge/core/storage/project_store.dart';
import 'package:clipforge/core/update/update_info.dart';
import 'package:clipforge/ui/app.dart';
import 'package:clipforge/ui/app_prefs.dart';
import 'package:clipforge/ui/claude/claude_helper.dart';
import 'package:clipforge/ui/photos/photo_session.dart';
import 'package:clipforge/ui/publish_service.dart';
import 'package:clipforge/ui/services.dart';
import 'package:clipforge/ui/update/update_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import '../test/ui/fake_player.dart';

/// Answers the system's folder window.
class NextFolder implements PublishService {
  String? next;
  @override
  bool get canShare => false;
  @override
  Future<String?> chooseFolder({String title = kChooseKitFolder}) async => next;
  @override
  Future<String> appKitFolder(String name) async => '';
  @override
  Future<String?> saveToAlbum(String path, String album) async => null;
  @override
  Future<void> showInFolder(String path) async {}
  @override
  Future<void> openUrl(String url) async {}
  @override
  Future<bool> share(List<String> paths, {String? text, String? subject}) async =>
      false;
}

/// The whole app; everything it keeps goes under [root].
Widget photosApp({
  required String root,
  required AppPrefs prefs,
  required RecycleBin bin,
  NextFolder? folders,
  DocumentService? documents,
  Key? key,
}) =>
    ProviderScope(
      key: key,
      overrides: [
        projectStoreProvider.overrideWith(
            (ref) => ProjectStore.atPath(p.join(root, 'projects'))),
        appPrefsProvider.overrideWithValue(prefs),
        mediaCleanupProvider.overrideWithValue((store) async => 0),
        photosSupportedProvider.overrideWithValue(true),
        photoDataDirProvider
            .overrideWithValue(() async => p.join(root, 'marks')),
        photoCacheDirProvider
            .overrideWithValue(() async => p.join(root, 'small')),
        photoFacesDirProvider
            .overrideWithValue(() async => p.join(root, 'faces')),
        recycleBinProvider.overrideWithValue(bin),
        // A computer without a graphics card (GitHub's Macs): media_kit
        // ends the whole app there when the editor opens.
        if (env('CLIPFORGE_STAND_IN_PLAYER', '') == '1')
          playerBackendProvider.overrideWithValue(FakeBackend()),
        if (documents != null)
          documentServiceProvider.overrideWithValue(documents),
        publishServiceProvider.overrideWithValue(folders ?? NextFolder()),
        updateFetcherProvider.overrideWithValue(
            () async => throw UpdateException('not in this run', kind: 'offline')),
        claudeHelperProvider.overrideWithValue(ClaudeHelperService(
            build: BuildInfo.current, os: 'android', loadBundle: () async => null)),
      ],
      child: const ClipForgeApp(),
    );

String env(String name, String otherwise) =>
    Platform.environment[name]?.trim().isNotEmpty == true
        ? Platform.environment[name]!.trim()
        : otherwise;
