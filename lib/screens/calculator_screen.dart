import 'package:flutter/material.dart';

import '../app_controller.dart';
import '../widgets/display_area.dart';
import '../widgets/karaoke_panel.dart';
import '../widgets/keypad.dart';
import '../widgets/playback_bar.dart';
import '../widgets/scientific_row.dart';
import 'settings_sheet.dart';
import 'song_picker_sheet.dart';

class CalculatorScreen extends StatelessWidget {
  const CalculatorScreen({super.key, required this.controller});

  final AppController controller;

  void _onKey(BuildContext context, String key) {
    if (controller.mode == AppMode.lyrics) {
      switch (key) {
        case '(':
          showSettingsSheet(context, controller);
          return;
        case ')':
          showSongPicker(context, controller);
          return;
        default:
          controller.pressLyricsKey(key);
      }
    } else {
      controller.pressCalculatorKey(key);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) {
            final inLyrics = controller.mode == AppMode.lyrics;
            final song = controller.currentSong;
            return Column(
              children: [
                Expanded(child: DisplayArea(controller: controller)),
                if (inLyrics && song != null) ...[
                  if (controller.karaokeEnabled)
                    KaraokePanel(controller: controller),
                  PlaybackBar(controller: controller),
                ],
                if (!inLyrics) ScientificRow(controller: controller),
                Expanded(
                  flex: 2,
                  child: Keypad(
                    onKey: (key) => _onKey(context, key),
                    onLongPressDot: controller.toggleMode,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
