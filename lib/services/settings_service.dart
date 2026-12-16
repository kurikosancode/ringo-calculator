import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Metadata of a song the user imported from the device.
class ImportedSongMeta {
  const ImportedSongMeta({required this.id, required this.title});

  final String id;
  final String title;

  Map<String, dynamic> toJson() => {'id': id, 'title': title};

  factory ImportedSongMeta.fromJson(Map<String, dynamic> json) {
    final id = json['id'] as String? ?? '';
    return ImportedSongMeta(id: id, title: json['title'] as String? ?? id);
  }
}

/// A cloud-library song the user has downloaded to this device.
class CloudSongMeta {
  const CloudSongMeta({
    required this.id,
    required this.title,
    required this.updatedAt,
  });

  final String id;
  final String title;
  final String updatedAt;

  Map<String, dynamic> toJson() =>
      {'id': id, 'title': title, 'updatedAt': updatedAt};

  factory CloudSongMeta.fromJson(Map<String, dynamic> json) {
    return CloudSongMeta(
      id: json['id'] as String? ?? '',
      title: json['title'] as String? ?? '',
      updatedAt: json['updatedAt'] as String? ?? '',
    );
  }
}

/// Typed access to everything the app persists.
class SettingsService {
  SettingsService(this._prefs);

  final SharedPreferences _prefs;

  static Future<SettingsService> load() async =>
      SettingsService(await SharedPreferences.getInstance());

  static const _clearTextKey = 'clearText';
  static const _clearTextListKey = 'clearTextList';
  static const _favoritesKey = 'favoriteSongIds';
  static const _importedSongsKey = 'importedSongs';
  static const _darkModeKey = 'darkMode';
  static const _calculatorModeKey = 'calculatorMode';
  static const _lastSongKey = 'lastSongId';
  static const _volumeKey = 'volume';
  static const _degreesKey = 'degrees';
  static const _playbackPositionsKey = 'playbackPositions';
  static const _recentSongIdsKey = 'recentSongIds';
  static const _keepScreenAwakeKey = 'keepScreenAwake';
  static const _lyricsFontScaleKey = 'lyricsFontScale';
  static const _typingSpeedKey = 'typingSpeed';
  static const _lyricsOverridesKey = 'lyricsOverrides';
  static const _cloudSongsKey = 'cloudSongs';

  String? get clearText => _prefs.getString(_clearTextKey);

  Future<void> setClearText(String value) async {
    await _prefs.setString(_clearTextKey, value);
  }

  List<String>? get clearTextList => _prefs.getStringList(_clearTextListKey);

  Future<void> setClearTextList(List<String> value) async {
    await _prefs.setStringList(_clearTextListKey, value);
  }

  Set<String> get favoriteSongIds =>
      (_prefs.getStringList(_favoritesKey) ?? const []).toSet();

  Future<void> setFavoriteSongIds(Set<String> ids) async {
    final sorted = ids.toList()..sort();
    await _prefs.setStringList(_favoritesKey, sorted);
  }

  bool get darkMode => _prefs.getBool(_darkModeKey) ?? false;

  Future<void> setDarkMode(bool value) async {
    await _prefs.setBool(_darkModeKey, value);
  }

  bool get calculatorMode => _prefs.getBool(_calculatorModeKey) ?? false;

  Future<void> setCalculatorMode(bool value) async {
    await _prefs.setBool(_calculatorModeKey, value);
  }

  String? get lastSongId => _prefs.getString(_lastSongKey);

  Future<void> setLastSongId(String id) async {
    await _prefs.setString(_lastSongKey, id);
  }

  double get volume => _prefs.getDouble(_volumeKey) ?? 1.0;

  Future<void> setVolume(double value) async {
    await _prefs.setDouble(_volumeKey, value);
  }

  bool get degrees => _prefs.getBool(_degreesKey) ?? true;

  Future<void> setDegrees(bool value) async {
    await _prefs.setBool(_degreesKey, value);
  }

  Map<String, double> get playbackPositions {
    final raw = _prefs.getString(_playbackPositionsKey);
    if (raw == null) {
      return const {};
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return const {};
      }
      return decoded.map(
        (key, value) => MapEntry(key.toString(), (value as num).toDouble()),
      );
    } catch (_) {
      return const {};
    }
  }

  Future<void> setPlaybackPositions(Map<String, double> positions) async {
    await _prefs.setString(_playbackPositionsKey, jsonEncode(positions));
  }

  List<String> get recentSongIds =>
      _prefs.getStringList(_recentSongIdsKey) ?? const [];

  Future<void> setRecentSongIds(List<String> ids) async {
    await _prefs.setStringList(_recentSongIdsKey, ids);
  }

  bool get keepScreenAwakeEnabled =>
      _prefs.getBool(_keepScreenAwakeKey) ?? true;

  Future<void> setKeepScreenAwakeEnabled(bool value) async {
    await _prefs.setBool(_keepScreenAwakeKey, value);
  }

  double get lyricsFontScale => _prefs.getDouble(_lyricsFontScaleKey) ?? 1.0;

  Future<void> setLyricsFontScale(double value) async {
    await _prefs.setDouble(_lyricsFontScaleKey, value);
  }

  double get typingSpeed => _prefs.getDouble(_typingSpeedKey) ?? 1.0;

  Future<void> setTypingSpeed(double value) async {
    await _prefs.setDouble(_typingSpeedKey, value);
  }

  /// Per-song edited lyrics, stored as songId -> JSON string in the same
  /// fragment format as the bundled asset files.
  Map<String, String> get lyricsOverrides {
    final raw = _prefs.getString(_lyricsOverridesKey);
    if (raw == null) {
      return const {};
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return const {};
      }
      return decoded.map(
        (key, value) => MapEntry(key.toString(), value.toString()),
      );
    } catch (_) {
      return const {};
    }
  }

  Future<void> setLyricsOverrides(Map<String, String> overrides) async {
    await _prefs.setString(_lyricsOverridesKey, jsonEncode(overrides));
  }

  List<CloudSongMeta> get cloudSongs {
    final raw = _prefs.getString(_cloudSongsKey);
    if (raw == null) {
      return const [];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return const [];
      }
      return decoded
          .whereType<Map>()
          .map((m) => CloudSongMeta.fromJson(Map<String, dynamic>.from(m)))
          .where((m) => m.id.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> setCloudSongs(List<CloudSongMeta> songs) async {
    final encoded = jsonEncode(songs.map((s) => s.toJson()).toList());
    await _prefs.setString(_cloudSongsKey, encoded);
  }

  List<ImportedSongMeta> get importedSongs {
    final raw = _prefs.getString(_importedSongsKey);
    if (raw == null) {
      return const [];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return const [];
      }
      return decoded
          .whereType<Map>()
          .map((m) => ImportedSongMeta.fromJson(Map<String, dynamic>.from(m)))
          .where((m) => m.id.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> setImportedSongs(List<ImportedSongMeta> songs) async {
    final encoded = jsonEncode(songs.map((s) => s.toJson()).toList());
    await _prefs.setString(_importedSongsKey, encoded);
  }
}
