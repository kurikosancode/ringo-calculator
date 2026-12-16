import 'package:flutter/material.dart';

import '../app_controller.dart';
import '../widgets/display_area.dart';
import '../widgets/keypad.dart';
import 'settings_sheet.dart';
import 'song_picker_sheet.dart';

class CalculatorScreen extends StatelessWidget {
  const CalculatorScreen({super.key, required this.controller});

  final AppController controller;

  static const _functionKeys = {
    'sin',
    'cos',
    'tan',
    'asin',
    'acos',
    'atan',
    'sqrt',
    'ln',
    'log',
    'abs',
    'exp',
    'floor',
    'ceil',
    'round',
  };

  void _handleKey(BuildContext context, String key) {
    final disguisedPlaying =
        controller.mode == AppMode.disguised && controller.isPlaying;

    if (_functionKeys.contains(key)) {
      if (!disguisedPlaying) {
        controller.insertFunction(key);
      }
      return;
    }
    switch (key) {
      case 'pi':
      case 'e':
        if (!disguisedPlaying) {
          controller.insertConstant(key);
        }
        return;
      case 'DEG':
        controller.toggleDegrees();
        return;
      case 'Hist':
        _showHistory(context);
        return;
    }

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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) {
            // LayoutBuilder (rather than MediaQuery.orientationOf) so the
            // layout reliably flips on rotation/resize. The display always
            // stays on top, full width; landscape just adds the scientific
            // columns to the keypad below it.
            return LayoutBuilder(
              builder: (context, constraints) {
                final isLandscape =
                    constraints.maxWidth > constraints.maxHeight;

                final keypad = Keypad(
                  onKey: (key) => _handleKey(context, key),
                  onLongPressDot: controller.toggleMode,
                  onLongPressC: controller.backspace,
                  onLongPressOpen: () => _onLongPressOpen(context),
                  onLongPressClose: () => _onLongPressClose(context),
                  scientific: isLandscape,
                  degrees: controller.degrees,
                );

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
