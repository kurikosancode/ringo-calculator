import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:wakelock_plus/wakelock_plus.dart';

import 'logic/lyrics_engine.dart';
import 'logic/math_evaluator.dart';
import 'models/lyric_line.dart';
import 'models/song.dart';
import 'services/audio_service.dart';
import 'services/cloud_library_service.dart';
import 'services/settings_service.dart';
import 'services/song_repository.dart';

/// disguised = looks and acts like a normal calculator, but '=' plays a song.
/// calculator = the real, unlocked calculator.
enum AppMode { disguised, calculator }

/// Single source of truth for the app: modes, calculator input, playback and
/// the lyrics frame shown on the display.
class AppController extends ChangeNotifier {
  AppController({
    required SettingsService settings,
    required SongRepository repository,
    required AudioService audio,
    required MathEvaluator evaluator,
    CloudLibraryService? cloudService,
  })  : _settings = settings,
        _repository = repository,
        _audio = audio,
        _evaluator = evaluator,
        _cloudService = cloudService ?? CloudLibraryService() {
    _ticker = Ticker(_onTick);
  }

  final SettingsService _settings;
  final SongRepository _repository;
  final AudioService _audio;
  final MathEvaluator _evaluator;
  final CloudLibraryService _cloudService;
  late final Ticker _ticker;
  final List<StreamSubscription<Object?>> _subscriptions = [];

  /// Separate notifier so theme changes don't rebuild the whole app on every
  /// playback tick.
  final ValueNotifier<bool> darkModeNotifier = ValueNotifier(false);

  List<Song> _songs = const [];
  Song? _currentSong;

  AppMode _mode = AppMode.disguised;

  // Playback.
  bool _isPlaying = false;
  bool _audioLoaded = false;
  bool _startingPlayback = false;
  bool _finishHandled = false;
  double _position = 0;
  double _duration = 0;
  double _anchorPosition = 0;
  DateTime _anchorTime = DateTime.now();
  DateTime _lastNotify = DateTime.now();
  DateTime _lastPositionSave = DateTime.now();
  LyricsFrame _frame = LyricsFrame.empty;

  // Disguised-mode display. Input shares the calculator expression buffer;
  // lyrics are only revealed after '=' starts a song (_lyricsShown).
  bool _lyricsShown = false;
  bool _showingClearText = false;

  // Calculator-mode state.
  String _expression = '';
  String _calculatorResult = '0';
  bool _resultShown = false;
  final List<String> _history = [];
  bool _degrees = true;

  // Mirrors of persisted settings.
  List<String> _clearTextList = const [];
  String _clearText = '';
  Set<String> _favoriteIds = {};
  Map<String, double> _savedPositions = const {};
  List<String> _recentSongIds = const [];
  Map<String, String> _lyricsOverrides = const {};
  Map<String, List<LyricLine>> _originalLyricsById = const {};
  Map<String, CloudSongMeta> _cloudMetas = {};
  List<CloudCatalogEntry> _cloudCatalog = const [];
  bool _cloudSyncing = false;
  String? _downloadingCloudId;
  double? _cloudDownloadProgress;
  bool _darkMode = false;
  double _volume = 1;
  bool _keepScreenAwakeEnabled = true;
  double _lyricsFontScale = 1;
  double _typingSpeed = 1;

  // ---------------------------------------------------------------------
  // Lifecycle
  // ---------------------------------------------------------------------

  Future<void> initialize() async {
    _clearTextList = _settings.clearTextList ?? await _loadDefaultClearTexts();
    _clearText = _settings.clearText ??
        (_clearTextList.isNotEmpty ? _clearTextList.first : '');
    _favoriteIds = _settings.favoriteSongIds;
    _savedPositions = Map<String, double>.from(_settings.playbackPositions);
    _recentSongIds = List<String>.from(_settings.recentSongIds);
    _lyricsOverrides = Map<String, String>.from(_settings.lyricsOverrides);
    _cloudMetas = {
      for (final meta in _settings.cloudSongs) meta.id: meta,
    };
    _keepScreenAwakeEnabled = _settings.keepScreenAwakeEnabled;
    _lyricsFontScale = _settings.lyricsFontScale.clamp(0.8, 1.5).toDouble();
    _typingSpeed = _settings.typingSpeed.clamp(0.5, 2.0).toDouble();
    _darkMode = _settings.darkMode;
    _volume = _settings.volume;
    _degrees = _settings.degrees;
    _evaluator.degrees = _degrees;
    _mode = _settings.calculatorMode ? AppMode.calculator : AppMode.disguised;
    darkModeNotifier.value = _darkMode;

    _songs = [
      ...await _repository.loadBundledSongs(),
      ...await _repository.loadImportedSongs(_settings.importedSongs),
      ...await _repository.loadCloudSongs(_settings.cloudSongs),
    ];

    // Remember the untouched lyrics so the editor can reset a song, then
    // layer any saved user edits on top.
    _originalLyricsById = {
      for (final song in _songs) song.id: song.lyrics,
    };
    if (_lyricsOverrides.isNotEmpty) {
      final overridden = <Song>[];
      for (final song in _songs) {
        final raw = _lyricsOverrides[song.id];
        if (raw == null) {
          overridden.add(song);
          continue;
        }
        try {
          final parsed = parseLyrics(raw);
          overridden.add(parsed.isEmpty ? song : song.copyWith(lyrics: parsed));
        } catch (_) {
          overridden.add(song);
        }
      }
      _songs = overridden;
    }

    final knownIds = _songs.map((song) => song.id).toSet();
    final cleanPositions = <String, double>{
      for (final entry in _savedPositions.entries)
        if (knownIds.contains(entry.key) && entry.value > 0)
          entry.key: entry.value,
    };
    if (cleanPositions.length != _savedPositions.length) {
      _savedPositions = cleanPositions;
      unawaited(_settings.setPlaybackPositions(cleanPositions));
    }
    final seenRecent = <String>{};
    final cleanRecent = <String>[];
    for (final id in _recentSongIds) {
      if (knownIds.contains(id) && seenRecent.add(id)) {
        cleanRecent.add(id);
      }
      if (cleanRecent.length >= 12) {
        break;
      }
    }
    if (cleanRecent.length != _recentSongIds.length) {
      _recentSongIds = cleanRecent;
      unawaited(_settings.setRecentSongIds(cleanRecent));
    }

    final lastId = _settings.lastSongId;
    Song? last;
    for (final song in _songs) {
      if (song.id == lastId) {
        last = song;
        break;
      }
    }
    _selectSongInternal(last ?? (_songs.isNotEmpty ? _songs.first : null));

    _subscriptions.addAll([
      _audio.positionStream.listen(_onAudioPosition),
      _audio.durationStream.listen(_onAudioDuration),
      _audio.completedStream.listen((completed) {
        if (completed) {
          _finishPlayback();
        }
      }),
    ]);
    await _audio.setVolume(_volume);
    notifyListeners();
  }

  Future<List<String>> _loadDefaultClearTexts() async {
    try {
      final decoded = jsonDecode(await rootBundle
          .loadString('assets/options/clear_text_options.json'));
      if (decoded is Map && decoded['textOptions'] is List) {
        return List<String>.from(decoded['textOptions'] as List);
      }
    } catch (_) {
      // Fall through to a sane default.
    }
    return const ['Hello'];
  }

  @override
  void dispose() {
    unawaited(_saveCurrentPosition());
    unawaited(_setKeepAwake(false));
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    _ticker.dispose();
    darkModeNotifier.dispose();
    unawaited(_audio.dispose());
    super.dispose();
  }

  // ---------------------------------------------------------------------
  // Songs
  // ---------------------------------------------------------------------

  List<Song> get songs => List.unmodifiable(_songs);
  Song? get currentSong => _currentSong;

  List<Song> get recentSongs {
    final byId = {for (final song in _songs) song.id: song};
    return List.unmodifiable([
      for (final id in _recentSongIds)
        if (byId[id] != null) byId[id]!,
    ]);
  }

  double? savedPositionFor(Song song) => _savedPositions[song.id];

  double _resumeStartPosition(Song song) {
    final saved = _savedPositions[song.id];
    if (saved == null || saved <= 0) {
      return 0;
    }
    final estimated = song.estimatedDuration.inMilliseconds / 1000;
    if (estimated > 0 && saved >= estimated - 1) {
      return 0;
    }
    return saved;
  }

  Future<void> _recordRecentSong(String songId) async {
    _recentSongIds = [
      songId,
      for (final id in _recentSongIds)
        if (id != songId) id,
    ].take(12).toList();
    await _settings.setRecentSongIds(_recentSongIds);
  }

  Future<void> _saveCurrentPosition([double? position]) async {
    final song = _currentSong;
    if (song == null) {
      return;
    }
    await _savePositionFor(song.id, position ?? _position);
  }

  Future<void> _savePositionFor(String songId, double position) async {
    if (position <= 0.01) {
      await _clearSavedPosition(songId);
      return;
    }
    _savedPositions = {..._savedPositions, songId: position};
    await _settings.setPlaybackPositions(_savedPositions);
  }

  Future<void> _clearSavedPosition(String songId) async {
    if (!_savedPositions.containsKey(songId)) {
      return;
    }
    _savedPositions = Map<String, double>.from(_savedPositions)..remove(songId);
    await _settings.setPlaybackPositions(_savedPositions);
  }

  void _selectSongInternal(
    Song? song, {
    double? startPosition,
    bool recordRecent = false,
  }) {
    _currentSong = song;
    _duration = 0;
    _audioLoaded = false;
    _finishHandled = false;
    _position =
        song == null ? 0 : (startPosition ?? _resumeStartPosition(song));
    _anchorPosition = _position;
    _anchorTime = DateTime.now();
    _lastPositionSave = _anchorTime;
    _frame = song == null
        ? LyricsFrame.empty
        : lyricsFrameAt(song.lyrics, _position, typingSpeed: _typingSpeed);
    _lyricsShown = false;
    _showingClearText = false;
    if (song != null) {
      unawaited(_settings.setLastSongId(song.id));
      if (recordRecent) {
        unawaited(_recordRecentSong(song.id));
      }
    }
  }

  Future<void> _haltPlayback() async {
    _isPlaying = false;
    _ticker.stop();
    _audioLoaded = false;
    _finishHandled = true;
    await _setKeepAwake(false);
    await _audio.stop();
  }

  Future<void> selectSong(Song song) async {
    await _saveCurrentPosition();
    if (_isPlaying) {
      await _haltPlayback();
    }
    _selectSongInternal(song, recordRecent: true);
    notifyListeners();
  }

  Future<String?> importSong({
    required String jsonPath,
    String? audioPath,
    required String title,
  }) async {
    try {
      final song = await _repository.importSong(
        jsonPath: jsonPath,
        audioPath: audioPath,
        title: title,
        existing: _settings.importedSongs,
      );
      if (song == null) {
        return 'That lyrics file has no valid lines.';
      }
      await _settings.setImportedSongs([
        ..._settings.importedSongs,
        ImportedSongMeta(id: song.id, title: song.title),
      ]);
      _songs = [..._songs, song];
      _originalLyricsById = {..._originalLyricsById, song.id: song.lyrics};
      notifyListeners();
      return null;
    } catch (_) {
      return 'Could not import the song.';
    }
  }

  Future<void> deleteSong(Song song) async {
    if (!song.isImported) {
      return;
    }
    if (_currentSong?.id == song.id) {
      await stop();
      _currentSong = null;
    }
    if (song.isCloud) {
      await _repository.deleteCloudSongFiles(song.id);
      if (_cloudMetas.remove(song.id) != null) {
        _cloudMetas = Map<String, CloudSongMeta>.from(_cloudMetas);
        await _settings.setCloudSongs(_cloudMetas.values.toList());
      }
    } else {
      await _repository.deleteImportedSong(song.id);
      await _settings.setImportedSongs(
        _settings.importedSongs.where((m) => m.id != song.id).toList(),
      );
    }
    _songs = _songs.where((s) => s.id != song.id).toList();
    if (_favoriteIds.remove(song.id)) {
      await _settings.setFavoriteSongIds(_favoriteIds);
    }
    await _clearSavedPosition(song.id);
    // Cloud downloads keep their editor overrides: re-downloading the song
    // restores your edits on top of the fresh base lyrics.
    if (!song.isCloud) {
      if (_lyricsOverrides.remove(song.id) != null) {
        _lyricsOverrides = Map<String, String>.from(_lyricsOverrides);
        await _settings.setLyricsOverrides(_lyricsOverrides);
      }
      _originalLyricsById = Map<String, List<LyricLine>>.from(
        _originalLyricsById,
      )..remove(song.id);
    }
    if (_recentSongIds.contains(song.id)) {
      _recentSongIds = _recentSongIds.where((id) => id != song.id).toList();
      await _settings.setRecentSongIds(_recentSongIds);
    }
    notifyListeners();
  }

  bool isFavorite(Song song) => _favoriteIds.contains(song.id);

  Future<void> toggleFavorite(Song song) async {
    if (!_favoriteIds.remove(song.id)) {
      _favoriteIds.add(song.id);
    }
    await _settings.setFavoriteSongIds(_favoriteIds);
    notifyListeners();
  }

  // ---------------------------------------------------------------------
  // Lyrics editing (per-song overrides over the bundled/imported lyrics)
  // ---------------------------------------------------------------------

  List<LyricLine> lyricsFor(String songId) {
    for (final song in _songs) {
      if (song.id == songId) {
        return song.lyrics;
      }
    }
    return const [];
  }

  List<LyricLine> originalLyricsFor(String songId) =>
      _originalLyricsById[songId] ?? lyricsFor(songId);

  bool hasLyricsOverride(String songId) => _lyricsOverrides.containsKey(songId);

  Future<void> saveLyricsOverride(
    String songId,
    List<LyricLine> lines,
  ) async {
    final encoded = jsonEncode(lines.map((line) => line.toJson()).toList());
    _lyricsOverrides = {..._lyricsOverrides, songId: encoded};
    await _settings.setLyricsOverrides(_lyricsOverrides);
    _applyLyricsToSong(songId, lines);
  }

  Future<void> resetLyricsOverride(String songId) async {
    if (_lyricsOverrides.remove(songId) != null) {
      _lyricsOverrides = Map<String, String>.from(_lyricsOverrides);
      await _settings.setLyricsOverrides(_lyricsOverrides);
    }
    _applyLyricsToSong(songId, originalLyricsFor(songId));
  }

  void _applyLyricsToSong(String songId, List<LyricLine> lines) {
    _songs = [
      for (final song in _songs)
        song.id == songId ? song.copyWith(lyrics: lines) : song,
    ];
    if (_currentSong?.id == songId) {
      _currentSong = _songs.firstWhere((song) => song.id == songId);
      _duration = 0;
      _frame = lyricsFrameAt(lines, _position, typingSpeed: _typingSpeed);
    }
    notifyListeners();
  }

  // ---------------------------------------------------------------------
  // Cloud library (GitHub-hosted catalog; songs download on demand)
  // ---------------------------------------------------------------------

  List<CloudCatalogEntry> get cloudCatalog => List.unmodifiable(_cloudCatalog);
  bool get isCloudSyncing => _cloudSyncing;
  String? get downloadingCloudId => _downloadingCloudId;
  double? get cloudDownloadProgress => _cloudDownloadProgress;

  bool isCloudDownloaded(String songId) => _cloudMetas.containsKey(songId);

  bool cloudUpdateAvailable(CloudCatalogEntry entry) {
    final downloaded = _cloudMetas[entry.id];
    return downloaded != null &&
        entry.updatedAt.isNotEmpty &&
        downloaded.updatedAt != entry.updatedAt;
  }

  Future<String?> syncCloudLibrary() async {
    if (_cloudSyncing) {
      return null;
    }
    _cloudSyncing = true;
    notifyListeners();
    try {
      _cloudCatalog = await _cloudService.fetchCatalog();
      return null;
    } catch (_) {
      return 'Could not reach the cloud library. Check your connection.';
    } finally {
      _cloudSyncing = false;
      notifyListeners();
    }
  }

  /// Downloads (or re-downloads, for updates) one catalog song into local
  /// storage and registers it. Returns an error message on failure.
  Future<String?> downloadCloudSong(CloudCatalogEntry entry) async {
    if (_downloadingCloudId != null) {
      return 'A download is already running.';
    }
    _downloadingCloudId = entry.id;
    _cloudDownloadProgress = 0;
    notifyListeners();

    final isCurrent = _currentSong?.id == entry.id;
    try {
      if (isCurrent && _isPlaying) {
        await _haltPlayback();
      }
      final mp3Bytes = await _cloudService.downloadFile(
        entry.mp3,
        onProgress: (progress) {
          _cloudDownloadProgress = progress * 0.75;
          notifyListeners();
        },
      );
      final jsonBytes = await _cloudService.downloadFile(
        entry.json,
        onProgress: (progress) {
          _cloudDownloadProgress = 0.75 + progress * 0.25;
          notifyListeners();
        },
      );
      await _repository.writeCloudSongFiles(
        entry.id,
        utf8.decode(jsonBytes),
        mp3Bytes,
      );

      final meta = CloudSongMeta(
        id: entry.id,
        title: entry.title,
        updatedAt: entry.updatedAt,
      );
      _cloudMetas = {..._cloudMetas, entry.id: meta};
      await _settings.setCloudSongs(_cloudMetas.values.toList());

      final loaded = await _repository.loadCloudSongs([meta]);
      if (loaded.isNotEmpty) {
        final base = loaded.first;
        _originalLyricsById = {..._originalLyricsById, entry.id: base.lyrics};
        var song = base;
        final rawOverride = _lyricsOverrides[entry.id];
        if (rawOverride != null) {
          try {
            final parsed = parseLyrics(rawOverride);
            if (parsed.isNotEmpty) {
              song = base.copyWith(lyrics: parsed);
            }
          } catch (_) {
            // Keep the freshly downloaded lyrics.
          }
        }
        _songs = [
          for (final existing in _songs)
            if (existing.id != entry.id) existing,
          song,
        ];
        if (isCurrent) {
          _currentSong = song;
          _duration = 0;
          final estimated = song.estimatedDuration.inMilliseconds / 1000;
          if (estimated > 0 && _position > estimated) {
            _position = estimated;
            _anchorPosition = _position;
          }
          _frame = lyricsFrameAt(
            song.lyrics,
            _position,
            typingSpeed: _typingSpeed,
          );
        }
      }
      return null;
    } catch (_) {
      return 'Download failed. Check your connection and try again.';
    } finally {
      _downloadingCloudId = null;
      _cloudDownloadProgress = null;
      notifyListeners();
    }
  }

  Future<List<LrcSearchResult>> searchLrcLyrics(
    String title,
    String artist,
  ) {
    return _cloudService.searchLrc(title, artist);
  }

  // ---------------------------------------------------------------------
  // Playback
  // ---------------------------------------------------------------------

  bool get isPlaying => _isPlaying;
  double get position => _position;
  double get volume => _volume;

  double get duration {
    if (_duration > 0) {
      return _duration;
    }
    return (_currentSong?.estimatedDuration.inMilliseconds ?? 0) / 1000;
  }

  double get _interpolatedPosition {
    if (!_isPlaying) {
      return _position;
    }
    final elapsed = DateTime.now().difference(_anchorTime).inMicroseconds / 1e6;
    final value = _anchorPosition + elapsed;
    final total = duration;
    return total > 0 ? math.min(value, total) : value;
  }

  Future<void> _setKeepAwake(bool enabled) async {
    try {
      if (enabled && _keepScreenAwakeEnabled) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
    } catch (_) {
      // Wake lock is a nice-to-have; never let it break playback.
    }
  }

  Future<void> _startPlayback() async {
    final song = _currentSong;
    if (song == null) {
      return;
    }
    _finishHandled = false;
    _lyricsShown = true;
    _showingClearText = false;
    _isPlaying = true;
    _startingPlayback = true;
    await _setKeepAwake(true);

    try {
      if (_audioLoaded) {
        await _audio.resume();
      } else if (song.audioAsset != null) {
        await _audio.playAsset(song.audioAsset!);
        _audioLoaded = true;
      } else if (song.audioFilePath != null) {
        await _audio.playFile(song.audioFilePath!);
        _audioLoaded = true;
      }
      if (_audioLoaded && _position > 0) {
        try {
          await _audio.seek(
            Duration(milliseconds: (_position * 1000).round()),
          );
        } catch (_) {
          // Seeking right after play can race preparation; audio is playing.
        }
      }
    } catch (error) {
      // Lyrics run on the ticker, so a failed audio call must not surface
      // as an unhandled async error or stop the typed lines.
      _audioLoaded = false;
      debugPrint('Audio playback failed for ${song.id}: $error');
    }

    // Anchor the lyric clock only now that audio playback has actually
    // started. Starting the ticker before the player is ready made lyrics
    // run ahead of the song; ignoring position events during startup (via
    // _startingPlayback) prevents stale zeroes from snapping lyrics back
    // to the beginning.
    _startingPlayback = false;
    _anchorPosition = _position;
    _anchorTime = DateTime.now();
    _lastPositionSave = _anchorTime;
    _updateFrame();
    if (!_ticker.isActive) {
      _ticker.start();
    }
    notifyListeners();
    // Songs without audio simply run on the ticker clock.
  }

  Future<void> play() async {
    final song = _currentSong;
    if (song == null) {
      return;
    }
    _position = 0;
    _anchorPosition = 0;
    _anchorTime = DateTime.now();
    _frame = LyricsFrame.empty;
    _showingClearText = false;
    _audioLoaded = false;
    await _recordRecentSong(song.id);
    await _startPlayback();
  }

  Future<void> resume() async {
    if (_isPlaying || _currentSong == null) {
      return;
    }
    await _startPlayback();
    notifyListeners();
  }

  Future<void> stop() async {
    final song = _currentSong;
    _isPlaying = false;
    _finishHandled = true;
    _ticker.stop();
    _position = 0;
    _anchorPosition = 0;
    _frame = LyricsFrame.empty;
    _expression = '';
    _resultShown = false;
    _lyricsShown = false;
    _showingClearText = false;
    _audioLoaded = false;
    await _setKeepAwake(false);
    if (song != null) {
      await _clearSavedPosition(song.id);
    }
    await _audio.stop();
    notifyListeners();
  }

  void _onTick(Duration _) {
    if (!_isPlaying) {
      return;
    }
    _position = _interpolatedPosition;
    final now = DateTime.now();
    if (now.difference(_lastPositionSave).inSeconds >= 5) {
      _lastPositionSave = now;
      unawaited(_saveCurrentPosition(_position));
    }
    final changed = _updateFrame();
    if (changed || now.difference(_lastNotify).inMilliseconds >= 100) {
      _lastNotify = now;
      notifyListeners();
    }
    if (duration > 0 && _position >= duration) {
      _finishPlayback();
    }
  }

  bool _updateFrame() {
    final song = _currentSong;
    if (song == null) {
      return false;
    }
    final frame = lyricsFrameAt(
      song.lyrics,
      _position,
      typingSpeed: _typingSpeed,
    );
    final changed = frame.displayText != _frame.displayText ||
        frame.colorName != _frame.colorName ||
        frame.currentLineIndex != _frame.currentLineIndex;
    _frame = frame;
    return changed;
  }

  void _onAudioPosition(Duration position) {
    if (!_isPlaying || _startingPlayback) {
      return;
    }
    final seconds = position.inMilliseconds / 1000;
    final expected = _interpolatedPosition;
    // Ignore stale/backwards events (e.g. a late 0 from stop()); only
    // re-anchor when the player has drifted noticeably from the clock.
    if (seconds < expected - 0.5) {
      return;
    }
    if ((seconds - expected).abs() > 0.75) {
      _anchorPosition = seconds;
      _anchorTime = DateTime.now();
      _position = seconds;
      if (_updateFrame()) {
        notifyListeners();
      }
    }
  }

  void _onAudioDuration(Duration duration) {
    _duration = duration.inMilliseconds / 1000;
    notifyListeners();
  }

  void _finishPlayback() {
    if (_finishHandled || !_isPlaying) {
      return;
    }
    _finishHandled = true;
    unawaited(_handlePlaybackFinished());
  }

  Future<void> _handlePlaybackFinished() async {
    _isPlaying = false;
    _ticker.stop();
    _position = duration;
    _updateFrame();
    _audioLoaded = false;
    await _setKeepAwake(false);

    final finished = _currentSong;
    if (finished != null) {
      await _clearSavedPosition(finished.id);
    }

    // One '=' press plays one song; the final line stays on screen until
    // the next key press.
    notifyListeners();
  }

  bool get isLyricsShown => _lyricsShown;

  // ---------------------------------------------------------------------
  // Display + keypad
  // ---------------------------------------------------------------------

  AppMode get mode => _mode;

  String get displayText {
    if (_mode == AppMode.calculator) {
      if (_resultShown) {
        return _calculatorResult;
      }
      return _expression.isEmpty ? '0' : _expression;
    }
    if (_showingClearText) {
      return _clearText;
    }
    if (_lyricsShown && _frame.displayText.isNotEmpty) {
      return _frame.displayText;
    }
    return _expression.isEmpty ? '0' : _expression;
  }

  String get displayColorName {
    if (_mode == AppMode.calculator) {
      return 'black';
    }
    if (_showingClearText) {
      return 'red';
    }
    if (_lyricsShown && _frame.displayText.isNotEmpty) {
      return _frame.colorName;
    }
    return 'black';
  }

  String? get calculatorPreview {
    if (_mode != AppMode.calculator || _resultShown) {
      return null;
    }
    final expression = _expression.trim();
    if (expression.isEmpty) {
      return null;
    }
    final result = _evaluator.evaluate(expression);
    return result == errorMessage ? null : result;
  }

  Future<void> toggleMode() async {
    _mode = _mode == AppMode.disguised ? AppMode.calculator : AppMode.disguised;
    _resultShown = false;
    await _settings.setCalculatorMode(_mode == AppMode.calculator);
    if (_mode == AppMode.calculator && _isPlaying) {
      // Unlocking the real calculator silences the song so the mode is
      // genuinely normal; the position is saved for a later '=' resume.
      _position = _interpolatedPosition;
      _anchorPosition = _position;
      await _saveCurrentPosition();
      await _haltPlayback();
      _lyricsShown = false;
    }
    notifyListeners();
  }

  /// Disguised-mode keys behave exactly like calculator input, except that
  /// '=' starts (or resumes) the selected song instead of evaluating.
  void pressDisguisedKey(String key) {
    if (key == '=') {
      _startSongFromEquals();
      return;
    }

    if (_isPlaying) {
      if (key == 'C') {
        _showClearText();
      } else if (key == '%') {
        unawaited(stop());
      }
      return;
    }

    _lyricsShown = false;
    if (_showingClearText) {
      _showingClearText = false;
      _expression = '';
      _resultShown = false;
    }
    pressCalculatorKey(key);
  }

  void _startSongFromEquals() {
    if (_isPlaying || _currentSong == null) {
      return;
    }
    _showingClearText = false;
    _expression = '';
    _resultShown = false;
    final total = duration;
    if (total > 0 && _position >= total - 0.2) {
      unawaited(play());
    } else if (_position > 0) {
      unawaited(resume());
    } else {
      unawaited(play());
    }
  }

  void _showClearText() {
    unawaited(stop());
    _showingClearText = true;
    notifyListeners();
  }

  void pressCalculatorKey(String key) {
    switch (key) {
      case 'C':
        _expression = '';
        _calculatorResult = '0';
        _resultShown = false;
        notifyListeners();
      case '=':
        _evaluate();
      case '%':
        _applyPercent();
      default:
        _appendCalculatorKey(key);
    }
  }

  void backspace() {
    if (_isPlaying) {
      return;
    }
    if (_mode == AppMode.disguised) {
      if (_showingClearText) {
        return;
      }
      _lyricsShown = false;
    }
    _backspaceCalculator();
  }

  void _backspaceCalculator() {
    if (_resultShown) {
      _expression = _calculatorResult == errorMessage ? '' : _calculatorResult;
      _resultShown = false;
    }
    if (_expression.isEmpty) {
      notifyListeners();
      return;
    }

    const suffixes = [
      'floor(',
      'ceil(',
      'round(',
      'sqrt(',
      'asin(',
      'acos(',
      'atan(',
      'sin(',
      'cos(',
      'tan(',
      'log(',
      'exp(',
      'abs(',
      'ln(',
      'pi',
    ];
    var removed = false;
    for (final suffix in suffixes) {
      if (_expression.endsWith(suffix)) {
        _expression = _expression.substring(
          0,
          _expression.length - suffix.length,
        );
        removed = true;
        break;
      }
    }
    if (!removed) {
      _expression = _expression.substring(0, _expression.length - 1);
    }
    notifyListeners();
  }

  void _appendCalculatorKey(String key) {
    const operators = {'+', '-', '*', '/', '^', '%'};
    if (_resultShown) {
      if (operators.contains(key) && _calculatorResult != errorMessage) {
        _expression = _calculatorResult;
      } else {
        _expression = '';
      }
      _resultShown = false;
    }

    if (operators.contains(key)) {
      if (_expression.isEmpty && key != '-') {
        return;
      }
      if (_expression.isNotEmpty &&
          operators.contains(_expression[_expression.length - 1])) {
        _expression = _expression.substring(0, _expression.length - 1) + key;
        notifyListeners();
        return;
      }
    }

    if (key == '.') {
      final tail =
          RegExp(r'(\d*\.?\d*)$').firstMatch(_expression)?.group(0) ?? '';
      if (tail.contains('.')) {
        return;
      }
      _expression += tail.isEmpty ? '0.' : '.';
      notifyListeners();
      return;
    }

    _expression += key;
    notifyListeners();
  }

  void _evaluate() {
    final expression = _expression.isEmpty ? '0' : _expression;
    final result = _evaluator.evaluate(expression);
    _calculatorResult = result;
    _resultShown = true;
    if (result != errorMessage) {
      _history.insert(0, '$expression = $result');
      if (_history.length > 50) {
        _history.removeLast();
      }
    }
    notifyListeners();
  }

  void _applyPercent() {
    if (_resultShown && _calculatorResult != errorMessage) {
      _expression = _calculatorResult;
      _resultShown = false;
    }
    final match = RegExp(r'(\d+\.?\d*)$').firstMatch(_expression);
    if (match == null) {
      return;
    }
    final number = match.group(1)!;
    _expression = '${_expression.substring(0, match.start)}($number/100)';
    notifyListeners();
  }

  void insertFunction(String name) {
    if (_resultShown) {
      _expression = '';
      _resultShown = false;
    }
    _expression += '$name(';
    notifyListeners();
  }

  void insertConstant(String name) {
    if (_resultShown) {
      _expression = '';
      _resultShown = false;
    }
    _expression += name;
    notifyListeners();
  }

  List<String> get history => List.unmodifiable(_history);

  void reuseHistoryEntry(String entry) {
    final separator = entry.lastIndexOf(' = ');
    _expression = separator > 0 ? entry.substring(0, separator) : entry;
    _resultShown = false;
    notifyListeners();
  }

  bool get degrees => _degrees;

  Future<void> toggleDegrees() async {
    _degrees = !_degrees;
    _evaluator.degrees = _degrees;
    await _settings.setDegrees(_degrees);
    notifyListeners();
  }

  // ---------------------------------------------------------------------
  // Settings
  // ---------------------------------------------------------------------

  bool get darkMode => _darkMode;
  List<String> get clearTextList => List.unmodifiable(_clearTextList);
  String get clearText => _clearText;

  Future<void> setDarkMode(bool value) async {
    _darkMode = value;
    darkModeNotifier.value = value;
    await _settings.setDarkMode(value);
    notifyListeners();
  }

  Future<void> setVolume(double value) async {
    _volume = value;
    await _audio.setVolume(value);
    await _settings.setVolume(value);
    notifyListeners();
  }

  bool get keepScreenAwakeEnabled => _keepScreenAwakeEnabled;

  Future<void> setKeepScreenAwakeEnabled(bool value) async {
    _keepScreenAwakeEnabled = value;
    await _settings.setKeepScreenAwakeEnabled(value);
    await _setKeepAwake(value && _isPlaying);
    notifyListeners();
  }

  double get lyricsFontScale => _lyricsFontScale;

  Future<void> setLyricsFontScale(double value) async {
    _lyricsFontScale = value.clamp(0.8, 1.5).toDouble();
    await _settings.setLyricsFontScale(_lyricsFontScale);
    notifyListeners();
  }

  double get typingSpeed => _typingSpeed;

  Future<void> setTypingSpeed(double value) async {
    _typingSpeed = value.clamp(0.5, 2.0).toDouble();
    await _settings.setTypingSpeed(_typingSpeed);
    _updateFrame();
    notifyListeners();
  }

  Future<void> selectClearText(String text) async {
    _clearText = text;
    _showingClearText = false;
    await _settings.setClearText(text);
    notifyListeners();
  }

  Future<void> addClearText(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      return;
    }
    if (!_clearTextList.contains(trimmed)) {
      _clearTextList = [..._clearTextList, trimmed];
    }
    _clearText = trimmed;
    await _settings.setClearTextList(_clearTextList);
    await _settings.setClearText(trimmed);
    notifyListeners();
  }

  Future<void> removeClearText(String text) async {
    _clearTextList = _clearTextList.where((t) => t != text).toList();
    if (_clearText == text) {
      _clearText = _clearTextList.isNotEmpty ? _clearTextList.first : '';
    }
    await _settings.setClearTextList(_clearTextList);
    await _settings.setClearText(_clearText);
    notifyListeners();
  }
}
