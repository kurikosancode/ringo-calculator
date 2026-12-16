import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show AssetManifest, rootBundle;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/lyric_line.dart';
import '../models/song.dart';
import 'settings_service.dart';

/// Loads bundled songs from the asset bundle and imported songs from the
/// app documents directory.
class SongRepository {
  static const lyricsDir = 'assets/json';
  static const songsDir = 'assets/songs';

  Future<List<Song>> loadBundledSongs() async {
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    final assets = manifest.listAssets();
    final lyricAssets = assets
        .where((a) => a.startsWith('$lyricsDir/') && a.endsWith('.json'))
        .toList()
      ..sort();
    final audioAssets = assets
        .where((a) => a.startsWith('$songsDir/') && a.endsWith('.mp3'))
        .toSet();

    final songs = <Song>[];
    for (final asset in lyricAssets) {
      final id = p.basenameWithoutExtension(asset);
      final manifestPath = '$songsDir/$id.mp3';
      try {
        final lyrics = parseLyrics(await rootBundle.loadString(asset));
        if (lyrics.isEmpty) {
          continue;
        }
        songs.add(
          Song(
            id: id,
            title: formatSongTitle(id),
            lyrics: lyrics,
            // AssetSource paths are relative to the assets root: the audio
            // cache prepends 'assets/' itself, so store 'songs/<id>.mp3',
            // NOT 'assets/songs/<id>.mp3'.
            audioAsset:
                audioAssets.contains(manifestPath) ? 'songs/$id.mp3' : null,
          ),
        );
      } catch (_) {
        // Skip unreadable files instead of crashing the app.
      }
    }
    return songs;
  }

  Future<Directory> _importedDir() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, 'imported_songs'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<Directory> _cloudDir() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, 'cloud_songs'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<List<Song>> loadImportedSongs(List<ImportedSongMeta> metas) async {
    final dir = await _importedDir();
    final songs = <Song>[];
    for (final meta in metas) {
      final lyricsFile = File(p.join(dir.path, '${meta.id}.json'));
      final audioFile = File(p.join(dir.path, '${meta.id}.mp3'));
      if (!await lyricsFile.exists()) {
        continue;
      }
      try {
        final lyrics = parseLyrics(await lyricsFile.readAsString());
        if (lyrics.isEmpty) {
          continue;
        }
        songs.add(
          Song(
            id: meta.id,
            title: meta.title,
            lyrics: lyrics,
            audioFilePath: await audioFile.exists() ? audioFile.path : null,
            isImported: true,
          ),
        );
      } catch (_) {
        // Skip broken imports.
      }
    }
    return songs;
  }

  Future<List<Song>> loadCloudSongs(List<CloudSongMeta> metas) async {
    final dir = await _cloudDir();
    final songs = <Song>[];
    for (final meta in metas) {
      final lyricsFile = File(p.join(dir.path, '${meta.id}.json'));
      final audioFile = File(p.join(dir.path, '${meta.id}.mp3'));
      if (!await lyricsFile.exists()) {
        continue;
      }
      try {
        final lyrics = parseLyrics(await lyricsFile.readAsString());
        if (lyrics.isEmpty) {
          continue;
        }
        songs.add(
          Song(
            id: meta.id,
            title: meta.title,
            lyrics: lyrics,
            audioFilePath: await audioFile.exists() ? audioFile.path : null,
            isImported: true,
            isCloud: true,
          ),
        );
      } catch (_) {
        // Skip broken downloads; the user can re-download from the cloud.
      }
    }
    return songs;
  }

  Future<void> writeCloudSongFiles(
    String id,
    String jsonText,
    List<int> mp3Bytes,
  ) async {
    final dir = await _cloudDir();
    await File(p.join(dir.path, '$id.json')).writeAsString(jsonText);
    await File(p.join(dir.path, '$id.mp3')).writeAsBytes(mp3Bytes);
  }

  Future<void> deleteCloudSongFiles(String id) async {
    final dir = await _cloudDir();
    for (final extension in ['json', 'mp3']) {
      final file = File(p.join(dir.path, '$id.$extension'));
      if (await file.exists()) {
        await file.delete();
      }
    }
  }

  /// Copies a picked lyrics file (and optional audio file) into the app
  /// directory. Returns the new song, or null when the lyrics file is invalid.
  Future<Song?> importSong({
    required String jsonPath,
    String? audioPath,
    required String title,
    required List<ImportedSongMeta> existing,
  }) async {
    final lyricsText = await File(jsonPath).readAsString();
    final lyrics = parseLyrics(lyricsText);
    if (lyrics.isEmpty) {
      return null;
    }

    final dir = await _importedDir();
    final base = _slug(p.basenameWithoutExtension(jsonPath));
    final existingIds = existing.map((m) => m.id).toSet();
    var id = base;
    var suffix = 1;
    while (existingIds.contains(id)) {
      id = '${base}_${suffix++}';
    }

    await File(p.join(dir.path, '$id.json')).writeAsString(lyricsText);
    String? storedAudio;
    if (audioPath != null) {
      final target = p.join(dir.path, '$id.mp3');
      final source = File(audioPath);
      if (await source.exists()) {
        await source.copy(target);
        storedAudio = target;
      }
    }

    return Song(
      id: id,
      title: title,
      lyrics: lyrics,
      audioFilePath: storedAudio,
      isImported: true,
    );
  }

  Future<void> deleteImportedSong(String id) async {
    final dir = await _importedDir();
    for (final extension in ['json', 'mp3']) {
      final file = File(p.join(dir.path, '$id.$extension'));
      if (await file.exists()) {
        await file.delete();
      }
    }
  }

  static String _slug(String value) {
    final slug = value
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    return slug.isEmpty ? 'song' : slug;
  }
}

/// Parses a lyrics JSON file into sorted, typed lines.
List<LyricLine> parseLyrics(String raw) {
  final decoded = jsonDecode(raw);
  if (decoded is! List) {
    return const [];
  }
  final lines = <LyricLine>[];
  for (final item in decoded) {
    if (item is Map) {
      lines.add(LyricLine.fromJson(Map<String, dynamic>.from(item)));
    }
  }
  lines.sort((a, b) => a.startTime.compareTo(b.startTime));
  return lines;
}

/// `you'll_be_safe_here` -> `You'll Be Safe Here`
String formatSongTitle(String fileName) {
  return fileName
      .replaceAll('_', ' ')
      .split(' ')
      .where((word) => word.isNotEmpty)
      .map((word) => word[0].toUpperCase() + word.substring(1))
      .join(' ');
}
