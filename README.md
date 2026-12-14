# Ringo Calculator

A calculator that secretly plays songs and types out their lyrics, rebuilt from
the original Flutter project with a cleaner architecture and a few new features.

## How it works

- **Lyrics mode (default)**: the keypad doubles as a karaoke controller.
  - `=` plays the song and types out the timed lyrics character by character
  - `C` shows a customizable "clear message" (red), `%` stops playback
  - `(` opens settings, `)` opens the song library
  - any other key appends text to the display while nothing is playing
- **Calculator mode**: long-press `.` to toggle. A scientific row adds
  `sin cos tan √ ln log π e ^`, a DEG/RAD switch and a history list.
- Songs can be **searched, favorited and imported** (a lyrics `.json` plus an
  optional matching `.mp3`) from the song library.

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
  widgets/                 # display, keypad, playback bar, karaoke panel
assets/
  json/                    # per-song lyric timings
  songs/                   # per-song MP3s
  options/                 # default clear messages
test/                      # unit tests for the lyrics engine and math evaluator
```

Lyrics timing is computed purely from the audio playback position, so pause,
seek, speed changes and karaoke highlighting all stay in sync.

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

- This machine's default JDK is Java 25, which Gradle 8.3 cannot run on.
  `android/gradle.properties` points Gradle at JDK 17 via `org.gradle.java.home`.
  Remove/adjust that line if you build on another machine or upgrade the
  Gradle/AGP versions.
- `compileSdk` is 35 because `audioplayers` and
  `flutter_plugin_android_lifecycle` compile against it.
- `file_picker` is pinned to 8.x for compatibility with Flutter 3.24.

## Data notes

- Every bundled song has both a lyric JSON and an MP3.
- `apt.mp3` from the original project was dropped because it had no lyrics file.
- Duplicate timing files that only lived under `android/timings/` in the old
  project were not carried over.
