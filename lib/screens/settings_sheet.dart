import 'package:flutter/material.dart';

import '../app_controller.dart';
import 'song_picker_sheet.dart';

Future<void> showSettingsSheet(
  BuildContext context,
  AppController controller,
) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => FractionallySizedBox(
      heightFactor: 0.85,
      child: _SettingsSheet(controller: controller),
    ),
  );
}

class _SettingsSheet extends StatelessWidget {
  const _SettingsSheet({required this.controller});

  final AppController controller;

  Future<void> _addMessage(BuildContext context) async {
    final textController = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('New clear message'),
        content: TextField(
          controller: textController,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Type here'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, textController.text),
            child: const Text('Add'),
          ),
        ],
      ),
    );
    textController.dispose();
    if (text != null && text.trim().isNotEmpty) {
      await controller.addClearText(text);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        return SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            children: [
              Text('Settings', style: theme.textTheme.headlineSmall),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.dark_mode_outlined),
                title: const Text('Dark mode'),
                value: controller.darkMode,
                onChanged: controller.setDarkMode,
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.volume_up_outlined),
                title: const Text('Volume'),
                subtitle: Slider(
                  value: controller.volume,
                  onChanged: controller.setVolume,
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.stay_current_portrait_outlined),
                title: const Text('Keep screen on'),
                subtitle: const Text('While a song is playing'),
                value: controller.keepScreenAwakeEnabled,
                onChanged: controller.setKeepScreenAwakeEnabled,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.tips_and_updates_outlined),
                title: const Text('Show control hints'),
                value: controller.showHints,
                onChanged: controller.setShowHints,
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.format_size),
                title: Text(
                  'Lyrics text size · ${(controller.lyricsFontScale * 100).round()}%',
                ),
                subtitle: Slider(
                  value: controller.lyricsFontScale,
                  min: 0.8,
                  max: 1.5,
                  divisions: 7,
                  label: '${(controller.lyricsFontScale * 100).round()}%',
                  onChanged: controller.setLyricsFontScale,
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.speed_outlined),
                title: Text(
                  'Typing speed · ${controller.typingSpeed.toStringAsFixed(2).replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '')}x',
                ),
                subtitle: Slider(
                  value: controller.typingSpeed,
                  min: 0.5,
                  max: 2.0,
                  divisions: 6,
                  label: '${controller.typingSpeed.toStringAsFixed(2)}x',
                  onChanged: controller.setTypingSpeed,
                ),
              ),
              const Divider(),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Clear messages',
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () => _addMessage(context),
                    icon: const Icon(Icons.add),
                    label: const Text('Add'),
                  ),
                ],
              ),
              for (final text in controller.clearTextList)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    text == controller.clearText
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked,
                    color: text == controller.clearText
                        ? theme.colorScheme.primary
                        : null,
                  ),
                  title: Text(text),
                  trailing: IconButton(
                    icon: const Icon(Icons.close, color: Colors.red),
                    onPressed: () => controller.removeClearText(text),
                  ),
                  onTap: () => controller.selectClearText(text),
                ),
              const Divider(),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.library_music_outlined),
                title: const Text('Song library'),
                subtitle: Text('${controller.songs.length} songs'),
                onTap: () {
                  Navigator.pop(context);
                  showSongPicker(context, controller);
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.file_download_outlined),
                title: const Text('Import song'),
                subtitle:
                    const Text('Pick a lyrics .json (and optionally its .mp3)'),
                onTap: () => pickAndImportSong(context, controller),
              ),
              const Divider(),
              const ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(Icons.calculate_outlined),
                title: Text('Mode and editing shortcuts'),
                subtitle: Text(
                  'Long-press "." switches modes. In the disguised calculator, long-press "(" opens settings and ")" opens songs; long-press "C" deletes one character.',
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
