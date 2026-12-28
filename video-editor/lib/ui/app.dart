import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/links.dart' show kAppName;
import 'about.dart';
import 'app_menu.dart';
import 'claude/claude_helper.dart';
import 'claude/connect_claude.dart';
import 'feedback/feedback_screen.dart';
import 'help/help_screen.dart';
import 'help/tour.dart';
import 'help/whats_new.dart' show kWhatsNewId;
import 'settings/settings_screen.dart';
import 'home/home_screen.dart';
import 'theme.dart';
import 'update/update_controller.dart';
import 'update/update_ui.dart';

/// The app's navigator, for the menu bar (which sits above it).
final GlobalKey<NavigatorState> appNavigatorKey =
    GlobalKey<NavigatorState>(debugLabel: 'app navigator');

class ClipForgeApp extends ConsumerWidget {
  const ClipForgeApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tour = ref.watch(tourControllerProvider);
    final updates = ref.watch(updateControllerProvider);
    final claude = ref.watch(claudeHelperProvider);
    void withNavigator(void Function(BuildContext context) action) {
      final navigator = appNavigatorKey.currentState;
      if (navigator != null) action(navigator.context);
    }

    return MaterialApp(
      title: kAppName,
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      navigatorKey: appNavigatorKey,
      home: const HomeScreen(),
      // The app's menu bar: macOS in the system's bar; Windows and Linux
      // along the top of the window (see app_menu.dart for the tree).
      // Everywhere: the guided tour draws over every screen.
      builder: (context, child) => ListenableBuilder(
        listenable: updates,
        child: TourOverlayHost(child: child!),
        builder: (context, child) => AppMenuBar(
        help: HelpMenuActions(
          checkForUpdates: () => withNavigator(checkForUpdatesNow),
          connectClaude: claude.supported
              ? () => withNavigator((c) {
                    openConnectClaude(c);
                  })
              : null,
          openHelp: () => withNavigator((c) {
            // On the Photos page it is the help about photos.
            openHelp(c,
                about: appMenu.photos != null
                    ? HelpAbout.photos
                    : appMenu.editor != null
                        ? HelpAbout.videos
                        : null);
          }),
          showTour: () => tour.requestStart(appMenu.photos != null
              ? TourKind.photos
              : appMenu.editor != null
                  ? TourKind.videos
                  : null),
          showAbout: () => withNavigator((c) {
            showAboutClipForge(c);
          }),
          copyVersionInfo: () => withNavigator((c) {
            copyVersionInfo(c);
          }),
          sendFeedback: () => withNavigator((c) {
            openFeedback(c);
          }),
          showWhatsNew: () => withNavigator((c) {
            openHelp(c, articleId: kWhatsNewId);
          }),
          showShortcuts: () => withNavigator((c) {
            showHelpArticle(c, 'keyboard-shortcuts');
          }),
          showPhotoShortcuts: () => withNavigator((c) {
            showHelpArticle(c, 'photos-keys');
          }),
          openSettings: () => withNavigator((c) {
            openSettings(c);
          }),
        ),
        child: child!,
      ),
      ),
    );
  }
}
