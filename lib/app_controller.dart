import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart' show rootBundle;

import 'logic/lyrics_engine.dart';
import 'logic/math_evaluator.dart';
import 'models/song.dart';
import 'services/audio_service.dart';
import 'services/settings_service.dart';
import 'services/song_repository.dart';

enum AppMode { lyrics, calculator }

/// Single source of truth for the app: modes, calculator input, playback and
/// the lyrics frame shown on the display.
class AppController extends ChangeNotifier {
  AppController({
    required SettingsService settings,
    required SongRepository repository,
    required AudioService audio,
    required MathEvaluator evaluator,
  })  : _settings = settings,
        _repository = repository,
        _audio = audio,
        _evaluator = evaluator {
    _ticker = Ticker(_onTick);
  }

  final SettingsService _settings;
  final SongRepository _repository;
  final AudioService _audio;
  final MathEvaluator _evaluator;
  late final Ticker _ticker;
  final List<StreamSubscription<Object?>> _subscriptions = [];

  /// Separate notifier so theme changes don't rebuild the whole app on every
  /// playback tick.
  final ValueNotifier<bool> darkModeNotifier = ValueNotifier(false);

  List<Song> _songs = const [];
  Song? _currentSong;
  List<KaraokeLine> _karaokeLines = const [];

  AppMode _mode = AppMode.lyrics;

  // Playback.
  bool _isPlaying = false;
  double _position = 0;
  double _duration = 0;
  double _anchorPosition = 0;
  DateTime _anchorTime = DateTime.now();
  DateTime _lastNotify = DateTime.now();
  LyricsFrame _frame = LyricsFrame.empty;

  // Lyrics-mode display.
  String _manualText = '0';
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
  bool _karaokeEnabled = true;
  bool _darkMode = false;
  double _volume = 1;
  double _playbackRate = 1;

  // ---------------------------------------------------------------------
  // Lifecycle
  // ---------------------------------------------------------------------

  Future<void> initialize() async {
    _clearTextList = _settings.clearTextList ?? await _loadDefaultClearTexts();
    _clearText =
        _settings.clearText ?? (_clearTextList.isNotEmpty ? _clearTextList.first : '');
    _favoriteIds = _settings.favoriteSongIds;
    _karaokeEnabled = _settings.karaokeEnabled;
    _darkMode = _settings.darkMode;
    _volume = _settings.volume;
    _playbackRate = _settings.playbackRate;
    _degrees = _settings.degrees;
    _evaluator.degrees = _degrees;
    _mode = _settings.calculatorMode ? AppMode.calculator : AppMode.lyrics;
    darkModeNotifier.value = _darkMode;

    _songs = [
      ...await _repository.loadBundledSongs(),
      ...await _repository.loadImportedSongs(_settings.importedSongs),
    ];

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
    await _audio.setRate(_playbackRate);
    notifyListeners();
  }

  Future<List<String>> _loadDefaultClearTexts() async {
    try {
      final decoded =
          jsonDecode(await rootBundle.loadString('assets/options/clear_text_options.json'));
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

  void _selectSongInternal(Song? song) {
    _currentSong = song;
    _karaokeLines = song == null ? const [] : groupKaraokeLines(song.lyrics);
    _position = 0;
    _anchorPosition = 0;
    _anchorTime = DateTime.now();
    _frame = LyricsFrame.empty;
    _manualText = '0';
    _showingClearText = false;
    if (song != null) {
      unawaited(_settings.setLastSongId(song.id));
    }
  }

  Future<void> selectSong(Song song) async {
    if (_isPlaying) {
      await stop();
    }
    _selectSongInternal(song);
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
      _karaokeLines = const [];
    }
    await _repository.deleteImportedSong(song.id);
    _songs = _songs.where((s) => s.id != song.id).toList();
    await _settings.setImportedSongs(
      _settings.importedSongs.where((m) => m.id != song.id).toList(),
    );
    if (_favoriteIds.remove(song.id)) {
      await _settings.setFavoriteSongIds(_favoriteIds);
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
  // Playback
  // ---------------------------------------------------------------------

  bool get isPlaying => _isPlaying;
  double get position => _position;
  double get playbackRate => _playbackRate;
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
    final elapsed =
        DateTime.now().difference(_anchorTime).inMicroseconds / 1e6;
    final value = _anchorPosition + elapsed * _playbackRate;
    final total = duration;
    return total > 0 ? math.min(value, total) : value;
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
    _manualText = '';
    _showingClearText = false;
    _isPlaying = true;
    if (!_ticker.isActive) {
      _ticker.start();
    }
    notifyListeners();
    if (song.audioAsset != null) {
      await _audio.playAsset(song.audioAsset!);
    } else if (song.audioFilePath != null) {
      await _audio.playFile(song.audioFilePath!);
    }
    // Songs without audio simply run on the ticker clock.
  }

  Future<void> pause() async {
    if (!_isPlaying) {
      return;
    }
    _position = _interpolatedPosition;
    _anchorPosition = _position;
    _isPlaying = false;
    _ticker.stop();
    await _audio.pause();
    notifyListeners();
  }

  Future<void> resume() async {
    if (_isPlaying || _currentSong == null) {
      return;
    }
    _anchorTime = DateTime.now();
    _isPlaying = true;
    _ticker.start();
    await _audio.resume();
    notifyListeners();
  }

  Future<void> togglePlayPause() async {
    if (_isPlaying) {
      return pause();
    }
    final total = duration;
    if (total > 0 && _position >= total - 0.2) {
      return play();
    }
    if (_position > 0) {
      return resume();
    }
    return play();
  }

  Future<void> stop() async {
    _isPlaying = false;
    _ticker.stop();
    _position = 0;
    _anchorPosition = 0;
    _frame = LyricsFrame.empty;
    _manualText = '0';
    _showingClearText = false;
    await _audio.stop();
    notifyListeners();
  }

  Future<void> seekTo(double seconds) async {
    final total = duration;
    final target = seconds.clamp(0.0, total > 0 ? total : 0.01);
    _position = target;
    _anchorPosition = target;
    _anchorTime = DateTime.now();
    _frame = lyricsFrameAt(_currentSong?.lyrics ?? const [], target);
    await _audio.seek(Duration(milliseconds: (target * 1000).round()));
    notifyListeners();
  }

  void _onTick(Duration _) {
    if (!_isPlaying) {
      return;
    }
    _position = _interpolatedPosition;
    final changed = _updateFrame();
    final now = DateTime.now();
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
    final frame = lyricsFrameAt(song.lyrics, _position);
    final changed = frame.displayText != _frame.displayText ||
        frame.colorName != _frame.colorName ||
        frame.currentLineIndex != _frame.currentLineIndex;
    _frame = frame;
    return changed;
  }

  void _onAudioPosition(Duration position) {
    if (!_isPlaying) {
      return;
    }
    _anchorPosition = position.inMilliseconds / 1000;
    _anchorTime = DateTime.now();
    _position = _anchorPosition;
    if (_updateFrame()) {
      notifyListeners();
    }
  }

  void _onAudioDuration(Duration duration) {
    _duration = duration.inMilliseconds / 1000;
    notifyListeners();
  }

  void _finishPlayback() {
    _isPlaying = false;
    _ticker.stop();
    _position = duration;
    _updateFrame();
    notifyListeners();
  }

  Future<void> setPlaybackRate(double value) async {
    _playbackRate = value;
    _anchorPosition = _interpolatedPosition;
    _anchorTime = DateTime.now();
    await _audio.setRate(value);
    await _settings.setPlaybackRate(value);
    notifyListeners();
  }

  // ---------------------------------------------------------------------
  // Karaoke
  // ---------------------------------------------------------------------

  bool get karaokeEnabled => _karaokeEnabled;
  List<KaraokeLine> get karaokeLines => _karaokeLines;
  int get karaokeIndex => karaokeIndexAt(_karaokeLines, _position);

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
    if (_frame.displayText.isNotEmpty) {
      return _frame.displayText;
    }
    return _manualText;
  }

  String get displayColorName {
    if (_mode == AppMode.calculator) {
      return 'black';
    }
    if (_showingClearText) {
      return 'red';
    }
    if (_frame.displayText.isNotEmpty) {
      return _frame.colorName;
    }
    return 'black';
  }

  Future<void> toggleMode() async {
    _mode =
        _mode == AppMode.lyrics ? AppMode.calculator : AppMode.lyrics;
    await _settings.setCalculatorMode(_mode == AppMode.calculator);
    notifyListeners();
  }

  void pressLyricsKey(String key) {
    switch (key) {
      case 'C':
        _showClearText();
      case '=':
        unawaited(play());
      case '%':
        unawaited(stop());
      default:
        if (_isPlaying) {
          return;
        }
        _appendManualText(key);
    }
  }

  void _appendManualText(String key) {
    if (_manualText == '0') {
      _manualText = key == '.' ? '0.' : key;
    } else {
      _manualText += key;
    }
    _showingClearText = false;
    notifyListeners();
  }

  void _showClearText() {
    unawaited(stop());
    _showingClearText = true;
    _manualText = _clearText;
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
        _expression =
            _expression.substring(0, _expression.length - 1) + key;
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
    _expression =
        '${_expression.substring(0, match.start)}($number/100)';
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

  Future<void> setKaraokeEnabled(bool value) async {
    _karaokeEnabled = value;
    await _settings.setKaraokeEnabled(value);
    notifyListeners();
  }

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
