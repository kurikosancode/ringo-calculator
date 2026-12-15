import 'package:flutter/material.dart';

/// The 5x4 calculator keypad. Its keys double as hidden controls in
/// disguised mode (long-presses), so it only reports presses and leaves the
/// meaning to the caller.
class Keypad extends StatelessWidget {
  const Keypad({
    super.key,
    required this.onKey,
    required this.onLongPressDot,
    required this.onLongPressC,
    required this.onLongPressOpen,
    required this.onLongPressClose,
  });

  final ValueChanged<String> onKey;
  final VoidCallback onLongPressDot;
  final VoidCallback onLongPressC;
  final VoidCallback onLongPressOpen;
  final VoidCallback onLongPressClose;

  static const List<List<String>> _rows = [
    ['C', '(', ')', '/'],
    ['7', '8', '9', '*'],
    ['4', '5', '6', '-'],
    ['1', '2', '3', '+'],
    ['%', '0', '.', '='],
  ];

  static const _operators = {'+', '-', '*', '/', '%', '(', ')'};

  String _label(String key) {
    switch (key) {
      case '*':
        return '×';
      case '/':
        return '÷';
      case '-':
        return '−';
      default:
        return key;
    }
  }

  VoidCallback? _onLongPress(String key) {
    switch (key) {
      case '.':
        return onLongPressDot;
      case 'C':
        return onLongPressC;
      case '(':
        return onLongPressOpen;
      case ')':
        return onLongPressClose;
      default:
        return null;
    }
  }

  Widget _buildKey(BuildContext context, String key) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isEquals = key == '=';
    final isOperator = _operators.contains(key);

    final foreground = isEquals
        ? colors.onPrimary
        : key == 'C'
            ? colors.error
            : isOperator
                ? colors.primary
                : colors.onSurface;

    return Expanded(
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Material(
          color: isEquals ? colors.primary : Colors.transparent,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () => onKey(key),
            onLongPress: _onLongPress(key),
            child: Center(
              child: Text(
                _label(key),
                style: TextStyle(
                  fontSize: isEquals ? 28 : 25,
                  fontWeight: FontWeight.w500,
                  color: foreground,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      color: theme.colorScheme.surfaceContainerLow,
      padding: const EdgeInsets.all(8),
      child: Column(
        children: [
          for (final row in _rows)
            Expanded(
              child: Row(
                children: [
                  for (final key in row) _buildKey(context, key),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
