import 'lyric_line.dart';

/// A song with bundled or imported lyrics and optional audio.
class Song {
  const Song({
    required this.id,
    required this.title,
    required this.lyrics,
    this.audioAsset,
    this.audioFilePath,
    this.isImported = false,
    this.isCloud = false,
  });

  final String id;
  final String title;
  final List<LyricLine> lyrics;

  /// Bundled asset path relative to `assets/`, e.g. `songs/last_christmas.mp3`.
  final String? audioAsset;

  /// Absolute path of an imported audio file.
  final String? audioFilePath;

  final bool isImported;

  /// Downloaded from the cloud library (files live in the cloud songs
  /// directory; counts as imported for storage purposes).
  final bool isCloud;

  bool get hasAudio => audioAsset != null || audioFilePath != null;

  Song copyWith({List<LyricLine>? lyrics, bool? isCloud}) {
    return Song(
      id: id,
      title: title,
      lyrics: lyrics ?? this.lyrics,
      audioAsset: audioAsset,
      audioFilePath: audioFilePath,
      isImported: isImported,
      isCloud: isCloud ?? this.isCloud,
    );
  }

  /// Rough length of the song when no audio file is available.
  Duration get estimatedDuration {
    if (lyrics.isEmpty) {
      return Duration.zero;
    }
    final last = lyrics.last;
    final seconds = last.startTime + last.charDelay * last.lyric.length + 3;
    return Duration(milliseconds: (seconds * 1000).round());
  }

  @override
  String toString() => 'Song($id)';
}
