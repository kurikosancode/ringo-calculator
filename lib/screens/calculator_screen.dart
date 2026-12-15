import 'package:flutter/material.dart';

import '../app_controller.dart';
import '../widgets/display_area.dart';
import '../widgets/keypad.dart';
import '../widgets/scientific_row.dart';
import 'settings_sheet.dart';
import 'song_picker_sheet.dart';

class CalculatorScreen extends StatelessWidget {
  const CalculatorScreen({super.key, required this.controller});

  final AppController controller;

  void _onKey(String key) {
    if (controller.mode == AppMode.lyrics) {
      controller.pressDisguisedKey(key);
    } else {
      controller.pressCalculatorKey(key);
    }
  }

  void _onLongPressOpen(BuildContext context) {
    if (controller.mode == AppMode.lyrics) {
      showSettingsSheet(context, controller);
    }
  }

  void _onLongPressClose(BuildContext context) {
    if (controller.mode == AppMode.lyrics) {
      showSongPicker(context, controller);
    }
  }

  Widget _hintBar(BuildContext context) {
    final theme = Theme.of(context);
    final inLyrics = controller.mode == AppMode.lyrics;
    return Container(
      width: double.infinity,
      color: theme.colorScheme.surfaceContainerHighest,
      padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
      child: Row(
        children: [
          Icon(
            Icons.lightbulb_outline,
            size: 18,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              inLyrics
                  ? 'Hold ( settings · hold ) songs · hold . calculator'
                  : 'Hold C deletes · hold . back to lyrics',
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.close, size: 18),
            tooltip: 'Dismiss hints',
            onPressed: controller.dismissHints,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) {
            final inLyrics = controller.mode == AppMode.lyrics;
            final isLandscape =
                MediaQuery.orientationOf(context) == Orientation.landscape;

            final keypad = Keypad(
              onKey: _onKey,
              onLongPressDot: controller.toggleMode,
              onLongPressC: controller.backspace,
              onLongPressOpen: () => _onLongPressOpen(context),
              onLongPressClose: () => _onLongPressClose(context),
            );

            if (!inLyrics && isLandscape) {
              return Column(
                children: [
                  if (controller.showHints) _hintBar(context),
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          flex: 5,
                          child: Column(
                            children: [
                              Expanded(
                                child: DisplayArea(controller: controller),
                              ),
                              ScientificRow(controller: controller),
                            ],
                          ),
                        ),
                        Expanded(flex: 6, child: keypad),
                      ],
                    ),
                  ),
                ],
              );
            }

            return Column(
              children: [
                if (controller.showHints) _hintBar(context),
                Expanded(child: DisplayArea(controller: controller)),
                Expanded(flex: 2, child: keypad),
              ],
            );
          },
        ),
      ),
    );
  }
}
