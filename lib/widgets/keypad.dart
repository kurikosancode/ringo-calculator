import 'package:flutter/material.dart';

/// The calculator keypad. In portrait it is the plain 4-column basic grid;
/// in landscape ([scientific]) it gains extra scientific columns on the
/// left, like official calculator apps — the display always stays on top.
///
/// Keys double as hidden controls in disguised mode (long-presses), so the
/// widget only reports presses and leaves the meaning to the caller.
class Keypad extends StatelessWidget {
  const Keypad({
    super.key,
    required this.onKey,
    required this.onLongPressDot,
    required this.onLongPressC,
    required this.onLongPressOpen,
    required this.onLongPressClose,
    required this.scientific,
    this.degrees = true,
  });

  final ValueChanged<String> onKey;
  final VoidCallback onLongPressDot;
  final VoidCallback onLongPressC;
  final VoidCallback onLongPressOpen;
  final VoidCallback onLongPressClose;

  /// Show the extra scientific columns (landscape).
  final bool scientific;

  /// Current angle unit, for the DEG/RAD key label.
  final bool degrees;

  static const List<List<String>> _basicRows = [
    ['C', '(', ')', '/'],
    ['7', '8', '9', '*'],
    ['4', '5', '6', '-'],
    ['1', '2', '3', '+'],
    ['%', '0', '.', '='],
  ];

  /// Basic keys keep the right four columns in the same positions; the
  /// left three columns are the extra scientific functions.
  static const List<List<String>> _landscapeRows = [
    ['sin', 'cos', 'tan', 'C', '(', ')', '/'],
    ['sqrt', 'ln', 'log', '7', '8', '9', '*'],
    ['pi', 'e', '^', '4', '5', '6', '-'],
    ['DEG', 'Hist', 'abs', '1', '2', '3', '+'],
    ['exp', 'floor', 'round', '%', '0', '.', '='],
  ];

  static const _operators = {'+', '-', '*', '/', '%', '(', ')'};

  static const _scientificKeys = {
    'sin',
    'cos',
    'tan',
    'sqrt',
    'ln',
    'log',
    'pi',
    'e',
    '^',
    'DEG',
    'Hist',
    'abs',
    'exp',
    'floor',
    'round',
  };

  String _label(String key) {
    switch (key) {
      case '*':
        return '×';
      case '/':
        return '÷';
      case '-':
        return '−';
      case 'sqrt':
        return '√';
      case 'pi':
        return 'π';
      case 'DEG':
        return degrees ? 'DEG' : 'RAD';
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
    final isScientific = _scientificKeys.contains(key);
    final isMetaKey = key == 'DEG' || key == 'Hist';

    final foreground = isEquals
        ? colors.onPrimary
        : key == 'C'
            ? colors.error
            : isMetaKey
                ? colors.onSurfaceVariant
                : isOperator || isScientific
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
                  fontSize: isEquals
                      ? 28
                      : isScientific
                          ? 17
                          : 25,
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
    final rows = scientific ? _landscapeRows : _basicRows;
    return Container(
      color: theme.colorScheme.surfaceContainerLow,
      padding: const EdgeInsets.all(8),
      child: Column(
        children: [
          for (final row in rows)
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
