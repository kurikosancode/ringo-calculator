import 'package:flutter/material.dart';

import '../app_controller.dart';
import '../models/lyric_line.dart';

/// The big calculator display. Shows the calculator expression, typed text or
/// the currently sung lyrics line.
class DisplayArea extends StatelessWidget {
  const DisplayArea({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = controller.displayText;
    final color = lyricColor(
      controller.displayColorName,
      fallback: theme.colorScheme.onSurface,
    );
    final baseFontSize = text.length > 60
        ? 20.0
        : text.length > 32
            ? 26.0
            : 32.0;
    final fontSize = controller.mode == AppMode.disguised
        ? baseFontSize * controller.lyricsFontScale
        : baseFontSize;
    final preview = controller.calculatorPreview;
    final showPreview = preview != null && preview != text;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      // Sit above the vertical center instead of hugging the keypad.
      alignment: const Alignment(1, -0.2),
      child: SingleChildScrollView(
        reverse: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              text.isEmpty ? ' ' : text,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: fontSize,
                fontWeight: FontWeight.w500,
                color: color,
              ),
            ),
            if (showPreview) ...[
              const SizedBox(height: 4),
              Text(
                '= $preview',
                textAlign: TextAlign.right,
                style: TextStyle(
                  fontSize: 16,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
