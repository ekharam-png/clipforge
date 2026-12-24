# Open list after 1.18.0

Collected from the owner's notes and tests while 1.18.0 was being tested.
Nothing here is built. Build only when the owner says so. Results of test
round 8 (Windows, Mac, phone) and Claude control test 6 were still open when
this list was written.

## Bugs and rough edges

- **Windows, delete a project:** "Could not delete the project
  (PathAccessException … Access is denied, errno = 5)". The projects folder was
  inside a OneDrive-synced Documents folder. Wanted: release our own handles
  first, retry, a plain message without the raw exception or path, and
  **Remove from list** for a project whose folder is gone or cannot be deleted.
- **Project storage:** audit where projects are kept, what happens when the
  folder moved or is cloud-synced, and whether sync locks explain slow
  "Saving…" on Windows. Consider a data folder outside synced folders, or a
  warning, or a setting.
- **Windows uninstaller:** uninstalling while ClipForge runs ends with "Some
  elements could not be removed". Wanted: the uninstaller (and installer)
  notices the running app and the Claude helper and offers "Close ClipForge and
  continue"; a tick box "Also delete my projects, settings and downloaded
  language packs" showing folder and size. Default for the box: proposed OFF;
  the owner has not confirmed.
- **Mac, several copies:** three ClipForge.app copies were on one Mac and could
  not be told apart. Wanted: the version in the window title / app name while
  in beta; at start, list other copies with version and folder and "Show in
  Finder" (never delete); check whether the Mac update leaves an old copy.
- **App icon:** all platforms still use the default Flutter icon.
- **Android, Google Play Protect "Harmful app blocked"** when installing the
  1.18.0 APK from the website. Likely triggers: the permission to install
  packages (in-app update) in an app from outside the store, the default icon,
  an unknown developer. Options, in order: own icon; phone update through the
  browser so the permission can go; a line on the website about "Install
  anyway"; Play Protect appeal (owner submits; per-file hash); Play Store
  private test.
- **Still unverified on real devices from 1.18:** the Mac 100-second stall
  after opening a project; the 8.3 GiB import; Cmd+? and Cmd+comma; the
  Applications hint; whisper.cpp with the in-app FFmpeg; the player-call fix on
  Windows; the phone section sheets.

## Ideas agreed in principle

- **One running copy:** a second start brings the first window to the front.
- **Performance setting:** Quiet / Balanced / Fast (processor threads for
  export and background work). Show memory and processor use in Copy version
  info.
- **Lighter preview** (smaller copy for long or 4K videos, full quality on
  export): larger piece of work; decide after the freeze reports.
- **Claude and project files:** check whether Claude can be handed a shared
  project file (.clipforge.zip) directly and understand it.

## Play Store private test (owner does the account part on their computer)

Needs from the app: an app bundle (.aab), a decision on Play App Signing (use
the same key so installed copies can move over), a build flavour without the
install-packages permission, a real icon, and a privacy page on the website.

## Phone menus (proposal, waiting for three answers)

- Bottom bar: only the most used; **More** always last. Nothing selected: Add,
  Text, Split, Select part, More. Clip: Done, Split, Speed, Sound, More,
  Delete (Look moves to More > Clip). Sound: "Edit" renamed **Volume**; Fit for
  music only; Only when speaking in the bar for a voice.
- More: the same headings in the same order as the computer menus (Clip, Part,
  Sound, Text and speech, View, Edit); Remove silences moves to Sound; a View
  group with Show sound waves and Snap.
- Three dots: only project and app items (Shape and size, Fade in and out,
  Publishing notes, Settings, Help, Send feedback).
- Long press: at most six lines, then "More…", then Delete. Empty place:
  Select part here first, one "Add…" line. Marker: add "Remove this marker".
- One place per item (Subtitle file and Marker only in Add).
- Project list: Check for updates only in Settings; one About line; long press
  on a card opens its menu.
- Open questions for the owner: is Look used less than Speed and Sound on the
  phone; should Select part be a bottom-bar button; may Check for updates live
  only in Settings.

## Related work elsewhere

A photo editor inside ClipForge (choose photos with stars, colours and labels;
edit JPEG; spot removal and skin touch-up; face names; RAW later) is planned
in a separate session. Agreed there: photos stay in their own folder, originals
never change, rejected photos are only marked until one button moves them to
the recycle bin, faces and names stay on the computer, two exports (social and
full size), Claude edits through the MCP with before/after and one-click undo.
Both lines of work share this repository, the version number and the release
workflow: one release at a time, from `main`, after analyze, the full tests
and a test build.
