import 'package:flutter_test/flutter_test.dart';
import 'package:ringo_calculator/services/cloud_library_service.dart';

void main() {
  test('catalog entry parsing', () {
    final entry = CloudCatalogEntry.fromJson(const {
      'id': 'beer',
      'title': 'Beer',
      'mp3': 'songs/beer.mp3',
      'json': 'json/beer.json',
      'updatedAt': '2026-12-16',
    });

    expect(entry.id, 'beer');
    expect(entry.title, 'Beer');
    expect(entry.mp3, 'songs/beer.mp3');
    expect(entry.json, 'json/beer.json');
    expect(entry.updatedAt, '2026-12-16');

    final sparse = CloudCatalogEntry.fromJson(const {'id': 'x'});
    expect(sparse.title, '');
    expect(sparse.updatedAt, '');
  });

  test('stripLrcTimestamps removes time tags', () {
    const synced = '[00:01.00]Hello world\n'
        '[00:02.50][00:03.00]Second line\n'
        '\n'
        '[01:05.5]Third';
    expect(
      stripLrcTimestamps(synced),
      'Hello world\nSecond line\nThird',
    );
  });

  test('LrcSearchResult prefers plain lyrics over synced', () {
    const plain = LrcSearchResult(
      trackName: 'Song',
      artistName: 'Artist',
      duration: 200,
      plainLyrics: 'Plain words',
      syncedLyrics: '[00:01.00]Synced words',
    );
    expect(plain.displayLyricsText, 'Plain words');

    const syncedOnly = LrcSearchResult(
      trackName: 'Song',
      artistName: 'Artist',
      duration: 0,
      plainLyrics: '',
      syncedLyrics: '[00:01.00]Synced words',
    );
    expect(syncedOnly.displayLyricsText, 'Synced words');
  });
}
