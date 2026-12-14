import 'package:flutter/material.dart';

import '../app_controller.dart';

/// Extra scientific functions shown above the keypad in calculator mode.
class ScientificRow extends StatelessWidget {
  const ScientificRow({super.key, required this.controller});

  final AppController controller;

  static const _functions = ['sin', 'cos', 'tan', 'sqrt', 'ln', 'log'];

  Widget _chip(BuildContext context, String label, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 6),
      child: ActionChip(
        label: Text(label),
        onPressed: onTap,
        visualDensity: VisualDensity.compact,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        children: [
          for (final function in _functions)
            _chip(
              context,
              function == 'sqrt' ? '√' : function,
              () => controller.insertFunction(function),
            ),
          _chip(context, 'π', () => controller.insertConstant('pi')),
          _chip(context, 'e', () => controller.insertConstant('e')),
          _chip(context, '^', () => controller.pressCalculatorKey('^')),
          _chip(
            context,
            controller.degrees ? 'DEG' : 'RAD',
            controller.toggleDegrees,
          ),
          _chip(context, 'History', () => _showHistory(context)),
        ],
      ),
    );
  }

  void _showHistory(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) {
        final history = controller.history;
        if (history.isEmpty) {
          return const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: Text('No calculations yet.')),
          );
        }
        return ListView.builder(
          itemCount: history.length,
          itemBuilder: (context, index) => ListTile(
            title: Text(history[index]),
            onTap: () {
              controller.reuseHistoryEntry(history[index]);
              Navigator.pop(context);
            },
          ),
        );
      },
    );
  }
}
