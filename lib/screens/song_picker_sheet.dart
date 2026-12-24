import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../app_controller.dart';
import '../models/song.dart';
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

  /// A downloaded/local song row: star favourite, edit button, tap to
  /// select. When [cloudEntry] is given the song came from the cloud
  /// library, so the subtitle and trailing actions reflect that.
  Widget _songTile(
    Song song, {
    CloudCatalogEntry? cloudEntry,
    bool cloudUpdate = false,
  }) {
    final controller = widget.controller;
    final theme = Theme.of(context);
    final isCurrent = controller.currentSong?.id == song.id;
    final isFavorite = controller.isFavorite(song);
    final savedPosition = controller.savedPositionFor(song);
    final downloading =
        cloudEntry != null && controller.downloadingCloudId == cloudEntry.id;
    final resumeSuffix =
        savedPosition != null && savedPosition >= 2
            ? ' · resume ${_formatDuration(savedPosition)}'
            : '';

    return ListTile(
      leading: IconButton(
        icon: Icon(
          isFavorite ? Icons.star : Icons.star_border,
          color: isFavorite ? Colors.amber : null,
        ),
        onPressed: () => controller.toggleFavorite(song),
      ),
      title: Row(
        children: [
          Flexible(
            child: Text(
              song.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: isCurrent ? const TextStyle(fontWeight: FontWeight.bold) : null,
            ),
          ),
          if (cloudUpdate) ...[
            const SizedBox(width: 8),
            Container(
              decoration: BoxDecoration(
                color: theme.colorScheme.primaryContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: Text('Update', style: theme.textTheme.labelSmall),
            ),
          ],
        ],
      ),
      subtitle: Text(
        cloudEntry != null
            ? '${cloudUpdate ? 'Cloud · update available' : 'Cloud · downloaded'}'
                ' · ${cloudEntry.updatedAt}$resumeSuffix'
            : '${song.lyrics.length} lyric segments'
                '${song.hasAudio ? '' : ' · no audio'}'
                '${song.isCloud ? ' · cloud' : song.isImported ? ' · imported' : ''}'
                '${controller.hasLyricsOverride(song.id) ? ' · edited' : ''}'
                '$resumeSuffix',
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (downloading)
            SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                value: controller.cloudDownloadProgress,
                strokeWidth: 2,
              ),
            )
          else if (cloudUpdate)
            IconButton(
              icon: const Icon(Icons.update),
              tooltip: 'Update song',
              onPressed: () => _downloadCloud(cloudEntry!),
            ),
          IconButton(
            icon: const Icon(Icons.edit_outlined),
            tooltip: 'Edit lyrics',
            onPressed: () => showLyricsEditor(context, controller, song),
          ),
          if (song.isImported && cloudEntry == null)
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
        if (mounted) {
          Navigator.pop(context);
        }
      },
    );
  }

  /// A cloud catalog entry that has not been downloaded yet: tap (or the
  /// download button) fetches it to the device.
  Widget _cloudTile(CloudCatalogEntry entry) {
    final controller = widget.controller;
    final downloading = controller.downloadingCloudId == entry.id;
    return ListTile(
      leading: const Icon(Icons.cloud_outlined),
      title: Text(
        entry.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text('Cloud · ${entry.updatedAt} · tap to download'),
      trailing: downloading
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    value: controller.cloudDownloadProgress,
                    strokeWidth: 2,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  controller.cloudDownloadProgress != null
                      ? '${(controller.cloudDownloadProgress! * 100).round()}%'
                      : '',
                ),
              ],
            )
          : IconButton(
              icon: const Icon(Icons.download),
              tooltip: 'Download song',
              onPressed: () => _downloadCloud(entry),
            ),
      onTap: downloading ? null : () => _downloadCloud(entry),
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final query = _query.toLowerCase();
        bool matches(String title) => title.toLowerCase().contains(query);

        final songs = controller.songs.where((song) => matches(song.title)).toList()
          ..sort((a, b) {
            final favoriteA = controller.isFavorite(a) ? 0 : 1;
            final favoriteB = controller.isFavorite(b) ? 0 : 1;
            if (favoriteA != favoriteB) {
              return favoriteA.compareTo(favoriteB);
            }
            return a.title.toLowerCase().compareTo(b.title.toLowerCase());
          });
        final downloadedById = {
          for (final song in controller.songs)
            if (song.isCloud) song.id: song,
        };
        final cloudEntries = controller.cloudCatalog
            .where((entry) => matches(entry.title))
            .toList();
        // Downloaded cloud songs are shown once, in the cloud section
        // (with full song-row actions), not again under "Your songs".
        final localSongs = songs
            .where((song) => !downloadedById.containsKey(song.id))
            .toList();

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
              child: ListView(
                padding: const EdgeInsets.only(bottom: 16),
                children: [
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
                          FilledButton.tonalIcon(
                            onPressed: null,
                            icon: const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            label: const Text('Syncing…'),
                          )
                        else
                          FilledButton.tonalIcon(
                            onPressed: _syncCloud,
                            icon: const Icon(Icons.sync, size: 18),
                            label: const Text('Sync'),
                          ),
                      ],
                    ),
                  ),
                  if (controller.cloudCatalog.isEmpty)
                    ListTile(
                      leading: const Icon(Icons.cloud_off_outlined),
                      title: const Text('No cloud songs yet'),
                      subtitle: const Text(
                        'Tap Sync to browse songs published from the PC generator.',
                      ),
                      onTap: controller.isCloudSyncing ? null : _syncCloud,
                    )
                  else
                    for (final entry in cloudEntries)
                      if (downloadedById.containsKey(entry.id))
                        _songTile(
                          downloadedById[entry.id]!,
                          cloudEntry: entry,
                          cloudUpdate: controller.cloudUpdateAvailable(entry),
                        )
                      else
                        _cloudTile(entry),
                  if (localSongs.isNotEmpty) ...[
                    const Padding(
                      padding: EdgeInsets.fromLTRB(16, 12, 16, 2),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Your songs',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                    for (final song in localSongs) _songTile(song),
                  ],
                  if (cloudEntries.isEmpty &&
                      localSongs.isEmpty &&
                      controller.cloudCatalog.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.all(32),
                      child: Center(child: Text('No songs match "$_query"')),
                    )
                  else if (cloudEntries.isEmpty &&
                      localSongs.isEmpty &&
                      controller.cloudCatalog.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(32),
                      child: Center(
                        child: Text('No songs yet. Import one!'),
                      ),
                    ),
                ],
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
