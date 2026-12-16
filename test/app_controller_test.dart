import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ringo_calculator/app_controller.dart';
import 'package:ringo_calculator/logic/math_evaluator.dart';
import 'package:ringo_calculator/models/lyric_line.dart';
import 'package:ringo_calculator/models/song.dart';
import 'package:ringo_calculator/services/audio_service.dart';
import 'package:ringo_calculator/services/cloud_library_service.dart';
import 'package:ringo_calculator/services/settings_service.dart';
import 'package:ringo_calculator/services/song_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _lines = [
  LyricLine(
    lyric: 'La ',
    startTime: 0,
    charDelay: 0.1,
    newLine: true,
    colorName: 'black',
  ),
  LyricLine(
    lyric: 'la ',
    startTime: 20,
    charDelay: 0.1,
    newLine: false,
    colorName: 'black',
  ),
  LyricLine(
    lyric: 'la',
    startTime: 40,
    charDelay: 0.1,
    newLine: false,
    colorName: 'black',
  ),
];

Song _song(String id, String title) => Song(
      id: id,
      title: title,
      lyrics: _lines,
      audioAsset: 'songs/$id.mp3',
    );

class _FakeAudioService extends AudioService {
  final List<String> playedAssets = [];
  int resumeCalls = 0;

  @override
  Stream<Duration> get positionStream => const Stream<Duration>.empty();

  @override
  Stream<Duration> get durationStream => const Stream<Duration>.empty();

  @override
  Stream<bool> get completedStream => const Stream<bool>.empty();

  @override
  Future<void> playAsset(String assetPath) async {
    playedAssets.add(assetPath);
  }

  @override
  Future<void> playFile(String filePath) async {
    playedAssets.add(filePath);
  }

  @override
  Future<void> pause() async {}

  @override
  Future<void> resume() async {
    resumeCalls++;
  }

  @override
  Future<void> stop() async {}

  @override
  Future<void> seek(Duration position) async {}

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<Duration?> getDuration() async => null;

  @override
  Future<void> dispose() async {}
}

class _FakeSongRepository extends SongRepository {
  _FakeSongRepository(this._songs);

  final List<Song> _songs;
  final Map<String, String> cloudJson = {};
  final Map<String, List<int>> cloudMp3 = {};

  @override
  Future<List<Song>> loadBundledSongs() async => _songs;

  @override
  Future<List<Song>> loadImportedSongs(List<ImportedSongMeta> metas) async =>
      const [];

  @override
  Future<List<Song>> loadCloudSongs(List<CloudSongMeta> metas) async => [
        for (final meta in metas)
          if (cloudJson.containsKey(meta.id))
            Song(
              id: meta.id,
              title: meta.title,
              lyrics: parseLyrics(cloudJson[meta.id]!),
              audioFilePath: 'cloud/${meta.id}.mp3',
              isImported: true,
              isCloud: true,
            ),
      ];

  @override
  Future<void> writeCloudSongFiles(
    String id,
    String jsonText,
    List<int> mp3Bytes,
  ) async {
    cloudJson[id] = jsonText;
    cloudMp3[id] = mp3Bytes;
  }

  @override
  Future<void> deleteCloudSongFiles(String id) async {
    cloudJson.remove(id);
    cloudMp3.remove(id);
  }
}

class _FakeCloudService extends CloudLibraryService {
  _FakeCloudService(this._catalog);

  final List<CloudCatalogEntry> _catalog;

  @override
  Future<List<CloudCatalogEntry>> fetchCatalog() async => _catalog;

  @override
  Future<List<int>> downloadFile(
    String relativePath, {
    void Function(double progress)? onProgress,
  }) async {
    onProgress?.call(1);
    if (relativePath.endsWith('.json')) {
      return utf8.encode(
        jsonEncode([
          {
            'lyric': 'Cloud ',
            'startTime': 0,
            'charDelay': 0.1,
            'newLine': true,
            'color': 'black',
          },
        ]),
      );
    }
    return [1, 2, 3];
  }
}

Future<AppController> _makeController(List<Song> songs) async {
  SharedPreferences.setMockInitialValues({});
  final settings = await SettingsService.load();
  final controller = AppController(
    settings: settings,
    repository: _FakeSongRepository(songs),
    audio: _FakeAudioService(),
    evaluator: MathEvaluator(),
  );
  await controller.initialize();
  return controller;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('calculator preview and backspace', () async {
    final controller = await _makeController([_song('a', 'Alpha')]);
    addTearDown(controller.dispose);

    await controller.toggleMode();
    controller.pressCalculatorKey('1');
    controller.pressCalculatorKey('+');
    controller.pressCalculatorKey('2');

    expect(controller.displayText, '1+2');
    expect(controller.calculatorPreview, '3');

    controller.backspace();
    expect(controller.displayText, '1+');
    expect(controller.calculatorPreview, isNull);

    controller.pressCalculatorKey('C');
    controller.insertFunction('sin');
    expect(controller.displayText, 'sin(');
    controller.backspace();
    expect(controller.displayText, '0');
  });

  test('saved positions restore on select and recents are tracked', () async {
    SharedPreferences.setMockInitialValues({
      'playbackPositions': jsonEncode({'beta': 12.0}),
    });
    final settings = await SettingsService.load();
    final alpha = _song('alpha', 'Alpha');
    final beta = _song('beta', 'Beta');
    final gamma = _song('gamma', 'Gamma');
    final controller = AppController(
      settings: settings,
      repository: _FakeSongRepository([beta, alpha, gamma]),
      audio: _FakeAudioService(),
      evaluator: MathEvaluator(),
    );
    addTearDown(controller.dispose);
    await controller.initialize();

    // First song in repository order is selected, with its saved position.
    expect(controller.currentSong?.id, 'beta');
    expect(controller.position, 12);
    expect(controller.savedPositionFor(beta), 12);

    await controller.selectSong(alpha);
    expect(controller.position, 0);
    await controller.selectSong(beta);
    expect(controller.position, 12);
    expect(
      controller.recentSongs.map((song) => song.id).toList(),
      ['beta', 'alpha'],
    );
  });

  test('disguised mode acts like a calculator until equals', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = await SettingsService.load();
    final audio = _FakeAudioService();
    final controller = AppController(
      settings: settings,
      repository: _FakeSongRepository([_song('beta', 'Beta')]),
      audio: audio,
      evaluator: MathEvaluator(),
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await controller.selectClearText('Secret!');

    // Typing behaves like a normal calculator.
    for (final key in ['1', '2', '+', '3']) {
      controller.pressDisguisedKey(key);
    }
    expect(controller.displayText, '12+3');
    expect(controller.isLyricsShown, isFalse);

    controller.pressDisguisedKey('C');
    expect(controller.displayText, '0');

    controller.pressDisguisedKey('5');
    controller.pressDisguisedKey('+');
    controller.pressDisguisedKey('5');

    // '=' starts the song instead of evaluating.
    controller.pressDisguisedKey('=');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(audio.playedAssets, ['songs/beta.mp3']);
    expect(controller.isPlaying, isTrue);
    expect(controller.isLyricsShown, isTrue);

    // '%' stops the song (hidden control while playing).
    controller.pressDisguisedKey('%');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(controller.isPlaying, isFalse);
    expect(controller.displayText, '0');

    // Playing again, then 'C' shows the clear message.
    controller.pressDisguisedKey('=');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(controller.isPlaying, isTrue);
    controller.pressDisguisedKey('C');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(controller.isPlaying, isFalse);
    expect(controller.displayText, 'Secret!');
  });

  test('lyrics overrides apply on load, save, and reset', () async {
    SharedPreferences.setMockInitialValues({
      'lyricsOverrides': jsonEncode({
        'beta': jsonEncode([
          {
            'lyric': 'Edited ',
            'startTime': 3.0,
            'charDelay': 0.2,
            'newLine': true,
            'color': 'red',
          },
        ]),
      }),
    });
    final settings = await SettingsService.load();
    final controller = AppController(
      settings: settings,
      repository: _FakeSongRepository([_song('beta', 'Beta')]),
      audio: _FakeAudioService(),
      evaluator: MathEvaluator(),
    );
    addTearDown(controller.dispose);
    await controller.initialize();

    expect(controller.hasLyricsOverride('beta'), isTrue);
    expect(controller.lyricsFor('beta').single.lyric, 'Edited ');
    expect(controller.lyricsFor('beta').single.colorName, 'red');
    expect(controller.originalLyricsFor('beta').first.lyric, 'La ');

    await controller.saveLyricsOverride('beta', const [
      LyricLine(
        lyric: 'New ',
        startTime: 5,
        charDelay: 0.05,
        newLine: true,
        colorName: 'blue',
      ),
    ]);
    final saved = jsonDecode(settings.lyricsOverrides['beta']!) as List;
    expect((saved.single as Map)['color'], 'blue');
    expect(controller.lyricsFor('beta').single.startTime, 5);

    await controller.resetLyricsOverride('beta');
    expect(settings.lyricsOverrides.containsKey('beta'), isFalse);
    expect(controller.hasLyricsOverride('beta'), isFalse);
    expect(controller.lyricsFor('beta').first.lyric, 'La ');
    expect(controller.lyricsFor('beta').first.colorName, 'black');
  });

  test('cloud sync and download registers and persists the song', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = await SettingsService.load();
    final controller = AppController(
      settings: settings,
      repository: _FakeSongRepository([_song('alpha', 'Alpha')]),
      audio: _FakeAudioService(),
      evaluator: MathEvaluator(),
      cloudService: _FakeCloudService(const [
        CloudCatalogEntry(
          id: 'beta',
          title: 'Beta',
          mp3: 'songs/beta.mp3',
          json: 'json/beta.json',
          updatedAt: '2026-12-16',
        ),
      ]),
    );
    addTearDown(controller.dispose);
    await controller.initialize();

    expect(controller.cloudCatalog, isEmpty);
    expect(await controller.syncCloudLibrary(), isNull);
    expect(controller.cloudCatalog.single.id, 'beta');
    expect(controller.isCloudDownloaded('beta'), isFalse);

    expect(
      await controller.downloadCloudSong(controller.cloudCatalog.single),
      isNull,
    );
    expect(controller.isCloudDownloaded('beta'), isTrue);
    final song = controller.songs.firstWhere((s) => s.id == 'beta');
    expect(song.isCloud, isTrue);
    expect(song.lyrics.single.lyric, 'Cloud ');
    expect(settings.cloudSongs.single.id, 'beta');
    expect(
      controller.cloudUpdateAvailable(controller.cloudCatalog.single),
      isFalse,
    );
  });
}
