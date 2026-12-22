# Ringo Calculator

A calculator that secretly plays songs and types out their lyrics, rebuilt from
the original Flutter project with a cleaner architecture and a few new features.

## How it works

The app has two modes that share the same calculator-looking keypad:

- **Disguised calculator (default)**: looks and behaves exactly like a normal
  calculator — digits, operators, parentheses, `%` and `C` all work as input.
  The only difference is `=`: instead of evaluating, it plays the selected
  song and types its lyrics into the display **one line at a time**,
  character by character, in sync with the music. Nothing on screen reveals
  a music player (no title, seek bar or buttons), and lyrics are never shown
  before `=` is pressed.
  Hidden controls in this mode: hold `(` for settings, hold `)` for the song
  library, hold `.` to unlock the real calculator. While a song plays, `%`
  stops it and `C` shows your custom clear message.
- **Real calculator**: hold `.` to switch. `=` evaluates normally, with a
  live result preview and long-press `C` to delete one character. In
  **landscape** (either mode) the display stays on top and the keypad gains
  extra scientific columns (`sin cos tan √ ln log π e ^`, DEG/RAD, history)
  beside the basic keys; portrait stays a plain basic calculator.
  Switching to this mode silences any playing song.
- Songs can be **searched, favorited and imported** (a lyrics `.json` plus an
  optional matching `.mp3`). The library also shows recently played songs and
  resume positions (`=` resumes where a song was left).
- Each song has a built-in **lyrics editor** (pencil icon in the library):
  tap a line to change its start time, seconds-per-character and color, or
  shift every timing at once. Edits are saved per song as overrides (bundled
  files stay untouched) and can be reset to the original. The editor can also
  **fetch lyric text from LRCLIB** (cloud icon): searched text is aligned to
  the song's existing timings — handy on a phone with no PC.
- Settings include dark mode, volume, keep-screen-on, lyric text size and
  typing speed.
- **Cloud library**: songs (MP3 + timing JSON) hosted in the
  `kurikosancode/ringo-calculator-library` repo. **Sync** in the library
  downloads the catalog; songs are fetched on demand, cached on-device for
  offline use, and flagged when a newer version exists. Publishing a song
  there (see generator `--publish-to`) reaches installed apps with no APK
  rebuild.
- **Automatic lyric timings**: `tools/lyrics_generator` transcribes an MP3
  into timing JSON with faster-whisper (speech VAD deliberately off — it
  rejects sung vocals). Options include reference text (`--lyrics`),
  LRCLIB auto-fetch (`--fetch-lyrics`), publishing to the cloud library
  (`--publish-to`), and a desktop GUI (`gui.py`). See that folder's README;
  generated drafts land in `tools/lyrics_generator/output/` for review.

## Project layout

```
lib/
  app_controller.dart      # single source of truth (ChangeNotifier)
  logic/
    lyrics_engine.dart     # pure functions: typed text + karaoke at a position
    math_evaluator.dart    # recursive-descent scientific expression parser
  models/                  # Song, LyricLine
  services/
    audio_service.dart     # thin wrapper around audioplayers
    settings_service.dart  # typed shared_preferences access
    song_repository.dart   # bundled assets + imported songs on disk
  screens/                 # calculator screen, settings and song picker sheets
  widgets/                 # display, keypad (basic + landscape scientific columns)
assets/
  json/                    # per-song lyric timings
  songs/                   # per-song MP3s
  options/                 # default clear messages
  images/                  # logo + generated app icon source
test/                      # unit tests for the controller, lyrics engine, math evaluator
tools/
  lyrics_generator/        # MP3 -> lyric timing JSON generator (Python) + prototype drafts
```

Lyrics timing is computed purely from the audio playback position, so the
typed line stays in sync with the song.

## Build

```powershell
flutter pub get
flutter analyze
flutter test

# Windows
flutter build windows

# Android APK
flutter build apk --release
```

The Android APK output is `build/app/outputs/flutter-apk/app-release.apk`.

### Android toolchain notes

- Gradle 8.3 cannot run on Java 25, so build Android with JDK 17: set
  `JAVA_HOME` to a JDK 17 install, or set `org.gradle.java.home` locally in
  `android/gradle.properties` (no machine-specific path is committed).
  On Linux: `sudo apt install openjdk-17-jdk`. Linux desktop builds also
  need `clang cmake ninja-build libgtk-3-dev`
  (`flutter build linux`).
- `compileSdk` is 35 because `audioplayers` and
  `flutter_plugin_android_lifecycle` compile against it.
- `file_picker` is pinned to 8.x for compatibility with Flutter 3.24.
- `wakelock_plus` is pinned to 1.3.3 for the same reason (it keeps the
  transitive `package_info_plus` on a Flutter 3.24-compatible version).
- Launcher icons and the native splash screen are generated from
  `assets/images/logo.png` / `assets/images/app_icon.png` with
  `flutter_launcher_icons` and `flutter_native_splash`.
- Release builds are signed with an upload keystore when
  `android/key.properties` exists. On this machine the keystore lives outside
  the repo at `%USERPROFILE%\.ringo-calculator\upload-keystore.jks` and
  `key.properties` is gitignored. Back both up somewhere safe: losing them
  means future updates cannot be installed over this signed APK. Without
  `key.properties`, release builds fall back to debug signing so the project
  still builds elsewhere.

## Data notes

- Every bundled song has both a lyric JSON and an MP3.
- `apt.mp3` from the original project was dropped because it had no lyrics file.
- Duplicate timing files that only lived under `android/timings/` in the old
  project were not carried over.
