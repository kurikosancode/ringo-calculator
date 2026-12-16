import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../app_controller.dart';
import '../services/cloud_library_service.dart';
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

  Future<void> _syncCloud() async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final error = await widget.controller.syncCloudLibrary();
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          error ??
              'Cloud library synced (${widget.controller.cloudCatalog.length} songs).',
        ),
      ),
    );
  }

  Future<void> _downloadCloud(CloudCatalogEntry entry) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final error = await widget.controller.downloadCloudSong(entry);
    messenger?.showSnackBar(
      SnackBar(content: Text(error ?? 'Downloaded ${entry.title}')),
    );
  }

  Future<void> _selectCloudSong(String songId) async {
    for (final song in widget.controller.songs) {
      if (song.id == songId) {
        await widget.controller.selectSong(song);
        break;
      }
    }
    if (mounted) {
      Navigator.pop(context);
    }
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
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 8, 2),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Cloud library',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  if (controller.isCloudSyncing)
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  else
                    TextButton.icon(
                      onPressed: _syncCloud,
                      icon: const Icon(Icons.sync, size: 18),
                      label: const Text('Sync'),
                    ),
                ],
              ),
            ),
            if (controller.cloudCatalog.isNotEmpty)
              SizedBox(
                height: (controller.cloudCatalog.length * 52.0)
                    .clamp(52.0, 172.0)
                    .toDouble(),
                child: ListView.builder(
                  padding: EdgeInsets.zero,
                  itemCount: controller.cloudCatalog.length,
                  itemBuilder: (context, index) {
                    final entry = controller.cloudCatalog[index];
                    final downloaded = controller.isCloudDownloaded(entry.id);
                    final update = controller.cloudUpdateAvailable(entry);
                    final downloading =
                        controller.downloadingCloudId == entry.id;
                    return ListTile(
                      dense: true,
                      leading: Icon(
                        downloaded
                            ? Icons.cloud_done_outlined
                            : Icons.cloud_outlined,
                      ),
                      title: Text(
                        entry.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        downloaded
                            ? update
                                ? 'Update available · ${entry.updatedAt}'
                                : 'Downloaded · ${entry.updatedAt}'
                            : 'Not downloaded · ${entry.updatedAt}',
                      ),
                      trailing: downloading
                          ? SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                value: controller.cloudDownloadProgress,
                                strokeWidth: 2,
                              ),
                            )
                          : downloaded
                              ? update
                                  ? IconButton(
                                      icon: const Icon(Icons.update),
                                      tooltip: 'Update song',
                                      onPressed: () => _downloadCloud(entry),
                                    )
                                  : const Icon(Icons.check)
                              : IconButton(
                                  icon: const Icon(Icons.download),
                                  tooltip: 'Download song',
                                  onPressed: () => _downloadCloud(entry),
                                ),
                      onTap: downloaded
                          ? () => _selectCloudSong(entry.id)
                          : () => _downloadCloud(entry),
                    );
                  },
                ),
              ),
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
                            '${song.isCloud ? ' · cloud' : song.isImported ? ' · imported' : ''}'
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
