import 'package:flutter/material.dart';

/// The 5x4 calculator keypad. Its keys double as controls in lyrics mode, so
/// it only reports presses and leaves the meaning to the caller.
class Keypad extends StatelessWidget {
  const Keypad({
    super.key,
    required this.onKey,
    required this.onLongPressDot,
  });

  final ValueChanged<String> onKey;
  final VoidCallback onLongPressDot;

  static const List<List<String>> _rows = [
    ['C', '(', ')', '/'],
    ['7', '8', '9', '*'],
    ['4', '5', '6', '-'],
    ['1', '2', '3', '+'],
    ['%', '0', '.', '='],
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      color: theme.colorScheme.surfaceContainerHighest,
      child: Column(
        children: [
          for (final row in _rows)
            Expanded(
              child: Row(
                children: [
                  for (final key in row)
                    Expanded(
                      child: InkWell(
                        onTap: () => onKey(key),
                        onLongPress: key == '.' ? onLongPressDot : null,
                        child: Center(
                          child: Text(
                            key,
                            style: TextStyle(
                              fontSize: 25,
                              fontWeight: FontWeight.bold,
                              color: theme.colorScheme.onSurface,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
