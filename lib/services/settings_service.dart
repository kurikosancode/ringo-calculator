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
  static const _karaokeKey = 'karaokeEnabled';
  static const _darkModeKey = 'darkMode';
  static const _calculatorModeKey = 'calculatorMode';
  static const _lastSongKey = 'lastSongId';
  static const _volumeKey = 'volume';
  static const _rateKey = 'playbackRate';
  static const _degreesKey = 'degrees';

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

  bool get karaokeEnabled => _prefs.getBool(_karaokeKey) ?? true;

  Future<void> setKaraokeEnabled(bool value) async {
    await _prefs.setBool(_karaokeKey, value);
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

  double get playbackRate => _prefs.getDouble(_rateKey) ?? 1.0;

  Future<void> setPlaybackRate(double value) async {
    await _prefs.setDouble(_rateKey, value);
  }

  bool get degrees => _prefs.getBool(_degreesKey) ?? true;

  Future<void> setDegrees(bool value) async {
    await _prefs.setBool(_degreesKey, value);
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
