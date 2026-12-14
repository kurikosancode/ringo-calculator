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
    final fontSize = text.length > 60
        ? 20.0
        : text.length > 32
            ? 26.0
            : 30.0;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      alignment: Alignment.bottomRight,
      child: SingleChildScrollView(
        reverse: true,
        child: Text(
          text.isEmpty ? ' ' : text,
          textAlign: TextAlign.right,
          style: TextStyle(
            fontSize: fontSize,
            fontWeight: FontWeight.bold,
            color: color,
          ),
        ),
      ),
    );
  }
}
