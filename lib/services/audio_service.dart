import 'package:audioplayers/audioplayers.dart';

/// Thin wrapper around [AudioPlayer] so the rest of the app never talks to
/// the audio plugin directly.
class AudioService {
  // Lazy so tests/subclasses can override the API without constructing the
  // platform player.
  late final AudioPlayer _player = AudioPlayer();

  Stream<Duration> get positionStream => _player.onPositionChanged;
  Stream<Duration> get durationStream => _player.onDurationChanged;
  Stream<bool> get completedStream => _player.onPlayerStateChanged
      .map((state) => state == PlayerState.completed);

  // Note: no stop() before play() — play() replaces the source itself, and
  // an explicit stop right before it can race the player preparation on
  // Android (stale position events / delayed start).
  Future<void> playAsset(String assetPath) async {
    await _player.play(AssetSource(assetPath));
  }

  Future<void> playFile(String filePath) async {
    await _player.play(DeviceFileSource(filePath));
  }

  Future<void> pause() => _player.pause();

  Future<void> resume() => _player.resume();

  Future<void> stop() => _player.stop();

  Future<void> seek(Duration position) => _player.seek(position);

  Future<void> setVolume(double volume) =>
      _player.setVolume(volume.clamp(0.0, 1.0).toDouble());

  Future<Duration?> getDuration() => _player.getDuration();

  Future<void> dispose() => _player.dispose();
}
