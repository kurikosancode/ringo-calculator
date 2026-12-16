import 'dart:convert';

import 'package:http/http.dart' as http;

/// One entry of the cloud library catalog (`index.json` in the library repo).
class CloudCatalogEntry {
  const CloudCatalogEntry({
    required this.id,
    required this.title,
    required this.mp3,
    required this.json,
    required this.updatedAt,
  });

  final String id;
  final String title;

  /// Repo-relative paths, e.g. `songs/beer.mp3`, `json/beer.json`.
  final String mp3;
  final String json;

  /// ISO date (YYYY-MM-DD); compared as a version stamp against downloads.
  final String updatedAt;

  factory CloudCatalogEntry.fromJson(Map<String, dynamic> json) {
    return CloudCatalogEntry(
      id: json['id'] as String? ?? '',
      title: json['title'] as String? ?? '',
      mp3: json['mp3'] as String? ?? '',
      json: json['json'] as String? ?? '',
      updatedAt: json['updatedAt'] as String? ?? '',
    );
  }
}

/// One LRCLIB search result.
class LrcSearchResult {
  const LrcSearchResult({
    required this.trackName,
    required this.artistName,
    required this.duration,
    required this.plainLyrics,
    required this.syncedLyrics,
  });

  final String trackName;
  final String artistName;
  final double duration;
  final String plainLyrics;
  final String syncedLyrics;

  factory LrcSearchResult.fromJson(Map<String, dynamic> json) {
    return LrcSearchResult(
      trackName: json['trackName'] as String? ?? '',
      artistName: json['artistName'] as String? ?? '',
      duration: (json['duration'] as num?)?.toDouble() ?? 0,
      plainLyrics: json['plainLyrics'] as String? ?? '',
      syncedLyrics: json['syncedLyrics'] as String? ?? '',
    );
  }

  /// Plain lyric lines, falling back to timestamp-stripped synced lyrics.
  String get displayLyricsText {
    final plain = plainLyrics.trim();
    if (plain.isNotEmpty) {
      return plain;
    }
    return stripLrcTimestamps(syncedLyrics);
  }
}

/// Removes `[mm:ss.xx]` timestamp tags from LRC text, keeping one lyric
/// line per output line.
String stripLrcTimestamps(String synced) {
  final lines = <String>[];
  for (final raw in synced.split('\n')) {
    final text = raw
        .replaceFirst(RegExp(r'^(\[\d{1,2}:\d{2}(\.\d+)?\])+\s*'), '')
        .trim();
    if (text.isNotEmpty) {
      lines.add(text);
    }
  }
  return lines.join('\n');
}

/// Talks to the GitHub-hosted cloud library and the LRCLIB lyrics database.
class CloudLibraryService {
  CloudLibraryService({http.Client? client})
      : _client = client ?? http.Client();

  final http.Client _client;

  /// Raw-content base of the library repo (branch `main`).
  static const libraryBaseUrl =
      'https://raw.githubusercontent.com/kurikosancode/ringo-calculator-library/main';

  static const _lrclibBase = 'https://lrclib.net/api';
  static const _userAgent = 'ringo-calculator/1.3';

  Future<List<CloudCatalogEntry>> fetchCatalog() async {
    final response = await _client.get(
      Uri.parse('$libraryBaseUrl/index.json'),
      headers: {'User-Agent': _userAgent},
    );
    if (response.statusCode != 200) {
      throw Exception('Cloud catalog HTTP ${response.statusCode}');
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! List) {
      throw const FormatException('Cloud catalog is not a list');
    }
    return decoded
        .whereType<Map>()
        .map((m) => CloudCatalogEntry.fromJson(Map<String, dynamic>.from(m)))
        .where((e) => e.id.isNotEmpty && e.mp3.isNotEmpty && e.json.isNotEmpty)
        .toList();
  }

  /// Downloads a repo-relative file from the library, reporting progress
  /// 0..1 when the server sends a content length.
  Future<List<int>> downloadFile(
    String relativePath, {
    void Function(double progress)? onProgress,
  }) async {
    final request = http.Request(
      'GET',
      Uri.parse('$libraryBaseUrl/$relativePath'),
    )..headers['User-Agent'] = _userAgent;
    final streamed = await _client.send(request);
    if (streamed.statusCode != 200) {
      await streamed.stream.drain<void>();
      throw Exception('Download HTTP ${streamed.statusCode} for $relativePath');
    }
    final total = streamed.contentLength;
    var received = 0;
    final bytes = <int>[];
    await for (final chunk in streamed.stream) {
      bytes.addAll(chunk);
      received += chunk.length;
      if (onProgress != null && total != null && total > 0) {
        onProgress(received / total);
      }
    }
    return bytes;
  }

  Future<List<LrcSearchResult>> searchLrc(String title, String artist) async {
    final query = {
      'q': '${artist.trim()} ${title.trim()}'.trim(),
      if (artist.trim().isNotEmpty) 'artist_name': artist.trim(),
    };
    final response = await _client.get(
      Uri.parse('$_lrclibBase/search').replace(queryParameters: query),
      headers: {'User-Agent': _userAgent},
    );
    if (response.statusCode != 200) {
      throw Exception('LRCLIB HTTP ${response.statusCode}');
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! List) {
      return const [];
    }
    return decoded
        .whereType<Map>()
        .map((m) => LrcSearchResult.fromJson(Map<String, dynamic>.from(m)))
        .where((r) => r.displayLyricsText.isNotEmpty)
        .toList();
  }
}
