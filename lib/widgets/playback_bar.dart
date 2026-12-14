import 'package:flutter/material.dart';

import '../app_controller.dart';

/// Compact transport controls shown under the lyrics display.
class PlaybackBar extends StatefulWidget {
  const PlaybackBar({super.key, required this.controller});

  final AppController controller;

  @override
  State<PlaybackBar> createState() => _PlaybackBarState();
}

class _PlaybackBarState extends State<PlaybackBar> {
  double? _dragValue;

  static const List<double> _rates = [0.75, 1, 1.25, 1.5, 2];

  String _format(double seconds) {
    final total = seconds.round();
    return '${total ~/ 60}:${(total % 60).toString().padLeft(2, '0')}';
  }

  double _nextRate(double current) {
    for (final rate in _rates) {
      if (rate > current + 0.001) {
        return rate;
      }
    }
    return _rates.first;
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final theme = Theme.of(context);
    final duration = controller.duration;
    final max = duration > 0 ? duration : 1.0;
    final value = (_dragValue ?? controller.position).clamp(0.0, max);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  controller.currentSong?.title ?? '',
                  style: theme.textTheme.labelLarge,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text(
                '${_format(value)} / ${_format(duration)}',
                style: theme.textTheme.labelSmall,
              ),
            ],
          ),
          Row(
            children: [
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  controller.isPlaying ? Icons.pause : Icons.play_arrow,
                ),
                onPressed: controller.togglePlayPause,
                tooltip: controller.isPlaying ? 'Pause' : 'Play',
              ),
              Expanded(
                child: Slider(
                  value: value,
                  max: max,
                  onChanged: (v) => setState(() => _dragValue = v),
                  onChangeEnd: (v) {
                    setState(() => _dragValue = null);
                    controller.seekTo(v);
                  },
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.stop),
                onPressed: controller.stop,
                tooltip: 'Stop',
              ),
              TextButton(
                onPressed: () =>
                    controller.setPlaybackRate(_nextRate(controller.playbackRate)),
                child: Text('${controller.playbackRate}x'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
