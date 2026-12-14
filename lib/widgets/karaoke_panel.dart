import 'package:flutter/material.dart';

import '../app_controller.dart';
import '../logic/lyrics_engine.dart';
import '../models/lyric_line.dart';

/// Shows the line being sung plus the next two lines.
class KaraokePanel extends StatelessWidget {
  const KaraokePanel({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final lines = controller.karaokeLines;
    if (lines.isEmpty) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final index = controller.karaokeIndex;
    final current = index >= 0 && index < lines.length ? lines[index] : null;
    final upcoming = <KaraokeLine>[
      for (var i = index + 1; i < lines.length && i <= index + 2; i++) lines[i],
    ];

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            current?.text ?? '',
            textAlign: TextAlign.right,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: lyricColor(
                current?.colorName ?? 'black',
                fallback: theme.colorScheme.onSurface,
              ),
            ),
          ),
          for (final line in upcoming)
            Text(
              line.text,
              textAlign: TextAlign.right,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }
}
