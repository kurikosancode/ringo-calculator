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
    if (controller.mode == AppMode.disguised) {
      controller.pressDisguisedKey(key);
    } else {
      controller.pressCalculatorKey(key);
    }
  }

  void _onLongPressOpen(BuildContext context) {
    if (controller.mode == AppMode.disguised) {
      showSettingsSheet(context, controller);
    }
  }

  void _onLongPressClose(BuildContext context) {
    if (controller.mode == AppMode.disguised) {
      showSongPicker(context, controller);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) {
            final keypad = Keypad(
              onKey: _onKey,
              onLongPressDot: controller.toggleMode,
              onLongPressC: controller.backspace,
              onLongPressOpen: () => _onLongPressOpen(context),
              onLongPressClose: () => _onLongPressClose(context),
            );

            // LayoutBuilder (rather than MediaQuery.orientationOf) so the
            // layout reliably flips on rotation/resize. Landscape shows the
            // scientific row in both modes, like official calculators.
            return LayoutBuilder(
              builder: (context, constraints) {
                final isLandscape =
                    constraints.maxWidth > constraints.maxHeight;

                if (isLandscape) {
                  return Row(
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
                  );
                }

                return Column(
                  children: [
                    Expanded(child: DisplayArea(controller: controller)),
                    Expanded(flex: 2, child: keypad),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }
}
