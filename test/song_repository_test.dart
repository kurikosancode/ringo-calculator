import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:ringo_calculator/services/song_repository.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('bundled songs use AssetSource-relative audio paths', () async {
    final songs = await SongRepository().loadBundledSongs();

    expect(songs, isNotEmpty);
    for (final song in songs) {
      final asset = song.audioAsset;
      if (asset == null) {
        continue;
      }
      // audioplayers' AudioCache prepends 'assets/' itself. If the stored
      // path also starts with 'assets/', playback silently fails with
      // "unable to load asset" while ticker-driven lyrics keep going.
      expect(asset, startsWith('songs/'), reason: song.id);
      expect(asset, isNot(startsWith('assets/')), reason: song.id);

      final data = await rootBundle.load('assets/$asset');
      expect(data.lengthInBytes, greaterThan(0), reason: song.id);
    }

    final lastChristmas =
        songs.firstWhere((song) => song.id == 'last_christmas');
    expect(lastChristmas.audioAsset, 'songs/last_christmas.mp3');
  });
}
