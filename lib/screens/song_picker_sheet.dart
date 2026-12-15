import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../app_controller.dart';
import '../services/song_repository.dart';
import 'lyrics_editor_sheet.dart';

Future<void> showSongPicker(
  BuildContext context,
  AppController controller,
) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => FractionallySizedBox(
      heightFactor: 0.85,
      child: SongPickerSheet(controller: controller),
    ),
  );
}

class SongPickerSheet extends StatefulWidget {
  const SongPickerSheet({super.key, required this.controller});

  final AppController controller;

  @override
  State<SongPickerSheet> createState() => _SongPickerSheetState();
}

class _SongPickerSheetState extends State<SongPickerSheet> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  String _formatDuration(double seconds) {
    final total = seconds.round();
    return '${total ~/ 60}:${(total % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final query = _query.toLowerCase();
        final songs = controller.songs
            .where((song) => song.title.toLowerCase().contains(query))
            .toList()
          ..sort((a, b) {
            final favoriteA = controller.isFavorite(a) ? 0 : 1;
            final favoriteB = controller.isFavorite(b) ? 0 : 1;
            if (favoriteA != favoriteB) {
              return favoriteA.compareTo(favoriteB);
            }
            return a.title.toLowerCase().compareTo(b.title.toLowerCase());
          });

        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _searchController,
                      onChanged: (value) => setState(() => _query = value),
                      decoration: InputDecoration(
                        prefixIcon: const Icon(Icons.search),
                        hintText: 'Search songs',
                        isDense: true,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filledTonal(
                    icon: const Icon(Icons.file_download),
                    tooltip: 'Import song',
                    onPressed: () => pickAndImportSong(context, controller),
                  ),
                ],
              ),
            ),
            if (_query.isEmpty && controller.recentSongs.isNotEmpty) ...[
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 4, 16, 6),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Recently played',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
              ),
              SizedBox(
                height: 38,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  itemCount: controller.recentSongs.length,
                  separatorBuilder: (context, index) =>
                      const SizedBox(width: 8),
                  itemBuilder: (context, index) {
                    final song = controller.recentSongs[index];
                    return ActionChip(
                      avatar: const Icon(Icons.history, size: 18),
                      label: Text(song.title),
                      onPressed: () async {
                        await controller.selectSong(song);
                        if (context.mounted) {
                          Navigator.pop(context);
                        }
                      },
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
            ],
            Expanded(
              child: songs.isEmpty
                  ? Center(
                      child: Text(
                        _query.isEmpty
                            ? 'No songs yet. Import one!'
                            : 'No songs match "$_query"',
                      ),
                    )
                  : ListView.builder(
                      itemCount: songs.length,
                      itemBuilder: (context, index) {
                        final song = songs[index];
                        final isCurrent = controller.currentSong?.id == song.id;
                        final isFavorite = controller.isFavorite(song);
                        final savedPosition = controller.savedPositionFor(song);
                        return ListTile(
                          leading: IconButton(
                            icon: Icon(
                              isFavorite ? Icons.star : Icons.star_border,
                              color: isFavorite ? Colors.amber : null,
                            ),
                            onPressed: () => controller.toggleFavorite(song),
                          ),
                          title: Text(
                            song.title,
                            style: isCurrent
                                ? const TextStyle(fontWeight: FontWeight.bold)
                                : null,
                          ),
                          subtitle: Text(
                            '${song.lyrics.length} lyric segments'
                            '${song.hasAudio ? '' : ' · no audio'}'
                            '${song.isImported ? ' · imported' : ''}'
                            '${controller.hasLyricsOverride(song.id) ? ' · edited' : ''}'
                            '${savedPosition != null && savedPosition >= 2 ? ' · resume ${_formatDuration(savedPosition)}' : ''}',
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                icon: const Icon(Icons.edit_outlined),
                                tooltip: 'Edit lyrics',
                                onPressed: () =>
                                    showLyricsEditor(context, controller, song),
                              ),
                              if (song.isImported)
                                IconButton(
                                  icon: const Icon(Icons.delete_outline),
                                  tooltip: 'Delete imported song',
                                  onPressed: () => controller.deleteSong(song),
                                )
                              else if (isCurrent)
                                const Icon(Icons.check),
                            ],
                          ),
                          onTap: () async {
                            await controller.selectSong(song);
                            if (context.mounted) {
                              Navigator.pop(context);
                            }
                          },
                        );
                      },
                    ),
            ),
          ],
        );
      },
    );
  }
}

/// Lets the user pick a lyrics `.json` and the matching `.mp3` (optional) and
/// hands them to the controller.
Future<void> pickAndImportSong(
  BuildContext context,
  AppController controller,
) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final result = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: ['json', 'mp3'],
    allowMultiple: true,
  );
  if (result == null) {
    return;
  }

  final files = result.files.where((file) => file.path != null).toList();
  final jsonFiles =
      files.where((file) => file.extension?.toLowerCase() == 'json').toList();
  final mp3Files =
      files.where((file) => file.extension?.toLowerCase() == 'mp3').toList();

  if (jsonFiles.length != 1) {
    messenger?.showSnackBar(
      const SnackBar(
        content: Text(
            'Select exactly one lyrics .json file, plus optionally its .mp3.'),
      ),
    );
    return;
  }

  final jsonFile = jsonFiles.single;
  final base = p.basenameWithoutExtension(jsonFile.path!);

  PlatformFile? audio;
  for (final file in mp3Files) {
    if (p.basenameWithoutExtension(file.path!).toLowerCase() ==
        base.toLowerCase()) {
      audio = file;
      break;
    }
  }
  if (audio == null && mp3Files.length == 1) {
    audio = mp3Files.single;
  }

  final error = await controller.importSong(
    jsonPath: jsonFile.path!,
    audioPath: audio?.path,
    title: formatSongTitle(base),
  );
  messenger?.showSnackBar(
    SnackBar(
      content: Text(error ?? 'Imported "$base".'),
    ),
  );
}
