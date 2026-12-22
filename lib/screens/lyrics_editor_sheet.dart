import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../app_controller.dart';
import '../logic/lyrics_engine.dart';
import '../models/lyric_line.dart';
import '../models/song.dart';
import '../services/cloud_library_service.dart';

Future<void> showLyricsEditor(
  BuildContext context,
  AppController controller,
  Song song,
) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => FractionallySizedBox(
      heightFactor: 0.92,
      child: LyricsEditorSheet(controller: controller, song: song),
    ),
  );
}

class _LineGroup {
  const _LineGroup(this.startIndex, this.endIndex);

  final int startIndex;
  final int endIndex; // exclusive
}

List<_LineGroup> _groupRanges(List<LyricLine> lines) {
  final groups = <_LineGroup>[];
  var start = 0;
  for (var i = 1; i < lines.length; i++) {
    if (lines[i].newLine) {
      groups.add(_LineGroup(start, i));
      start = i;
    }
  }
  if (lines.isNotEmpty) {
    groups.add(_LineGroup(start, lines.length));
  }
  return groups;
}

String _formatTime(double seconds) {
  final total = seconds.round();
  final minutes = total ~/ 60;
  final secs = (seconds % 60).toStringAsFixed(1).padLeft(4, '0');
  return '$minutes:$secs';
}

class LyricsEditorSheet extends StatefulWidget {
  const LyricsEditorSheet(
      {super.key, required this.controller, required this.song});

  final AppController controller;
  final Song song;

  @override
  State<LyricsEditorSheet> createState() => _LyricsEditorSheetState();
}

class _LyricsEditorSheetState extends State<LyricsEditorSheet> {
  late List<LyricLine> _edited;
  late bool _hasOverride;

  static const _colors = [
    'black',
    'red',
    'orange',
    'yellow',
    'green',
    'blue',
    'purple',
    'pink',
    'white',
  ];

  @override
  void initState() {
    super.initState();
    _edited = List<LyricLine>.of(widget.controller.lyricsFor(widget.song.id));
    _hasOverride = widget.controller.hasLyricsOverride(widget.song.id);
  }

  String _groupText(_LineGroup group) => _edited
      .sublist(group.startIndex, group.endIndex)
      .map((line) => line.lyric)
      .join()
      .trimRight();

  void _shiftAll(double delta) {
    setState(() {
      _edited = [
        for (final line in _edited)
          line.copyWith(
            startTime: math.max(0, line.startTime + delta),
          ),
      ];
    });
  }

  void _applyCharSpeed(double speed) {
    if (_edited.isEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('No lyric lines to respeed.')),
      );
      return;
    }
    setState(() => _edited = scaleCharDelays(_edited, speed));
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          'Char speed ×${speed.toStringAsFixed(2)} applied to all lines. '
          'Save to keep.',
        ),
      ),
    );
  }

  Future<void> _showCharSpeedDialog() async {
    if (_edited.isEmpty) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(content: Text('No lyric lines to respeed.')),
      );
      return;
    }
    var speed = 1.0;
    final applied = await showDialog<double>(
      context: context,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('Char speed (all lines)'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Scales the seconds-per-character of every line. '
                    'Above 1.00 types faster, below types slower.',
                  ),
                  const SizedBox(height: 16),
                  Slider(
                    value: speed,
                    min: 0.25,
                    max: 4.0,
                    divisions: 75,
                    label: '${speed.toStringAsFixed(2)}×',
                    onChanged: (value) => setDialogState(() => speed = value),
                  ),
                  Text(
                    '${speed.toStringAsFixed(2)}× '
                    '${speed > 1 ? 'faster' : speed < 1 ? 'slower' : 'original speed'}',
                    style: theme.textTheme.titleSmall,
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, null),
                  child: const Text('Cancel'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, speed),
                  child: const Text('Apply speed'),
                ),
              ],
            );
          },
        );
      },
    );
    if (applied != null && mounted) {
      _applyCharSpeed(applied);
    }
  }

  Future<void> _editGroup(_LineGroup group) async {
    final first = _edited[group.startIndex];
    final startController =
        TextEditingController(text: first.startTime.toStringAsFixed(2));
    final delayController =
        TextEditingController(text: first.charDelay.toStringAsFixed(3));
    var selectedColor =
        _colors.contains(first.colorName) ? first.colorName : 'black';
    String? errorText;

    final applied = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: Text(
                'Line at ${_formatTime(first.startTime)}',
                style: theme.textTheme.titleMedium,
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _groupText(group),
                      style: theme.textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: startController,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        labelText: 'Starts at (seconds)',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: delayController,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(
                        labelText: 'Seconds per character',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text('Color', style: theme.textTheme.labelLarge),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final color in _colors)
                          ChoiceChip(
                            label: Text(color),
                            selected: selectedColor == color,
                            avatar: CircleAvatar(
                              radius: 7,
                              backgroundColor: lyricColor(
                                color,
                                fallback: theme.colorScheme.onSurface,
                              ),
                            ),
                            onSelected: (_) {
                              setDialogState(() => selectedColor = color);
                            },
                          ),
                      ],
                    ),
                    if (errorText != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        errorText!,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: const Text('Cancel'),
                ),
                TextButton(
                  onPressed: () {
                    final newStart = double.tryParse(
                      startController.text.replaceAll(',', '.'),
                    );
                    final newDelay = double.tryParse(
                      delayController.text.replaceAll(',', '.'),
                    );
                    if (newStart == null || newStart < 0) {
                      setDialogState(
                        () => errorText = 'Enter a start time of 0 or more.',
                      );
                      return;
                    }
                    if (newDelay == null || newDelay <= 0) {
                      setDialogState(
                        () => errorText = 'Enter a character delay above 0.',
                      );
                      return;
                    }
                    Navigator.pop(dialogContext, true);
                  },
                  child: const Text('Apply'),
                ),
              ],
            );
          },
        );
      },
    );

    final newStart = double.tryParse(startController.text.replaceAll(',', '.'));
    final newDelay = double.tryParse(delayController.text.replaceAll(',', '.'));
    final chosenColor = selectedColor;
    startController.dispose();
    delayController.dispose();

    if (applied != true || newStart == null || newDelay == null) {
      return;
    }

    final delta = newStart - first.startTime;
    setState(() {
      for (var i = group.startIndex; i < group.endIndex; i++) {
        final line = _edited[i];
        _edited[i] = line.copyWith(
          startTime: math.max(0, line.startTime + delta),
          charDelay: newDelay,
          colorName: chosenColor,
        );
      }
    });
  }

  Future<void> _fetchLyrics() async {
    final titleController = TextEditingController(text: widget.song.title);
    final artistController = TextEditingController();
    var results = <LrcSearchResult>[];
    var searching = false;
    String? errorText;

    final chosenText = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('Fetch lyric text'),
              content: SizedBox(
                width: 420,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: titleController,
                            decoration: const InputDecoration(
                              labelText: 'Title',
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: artistController,
                            decoration: const InputDecoration(
                              labelText: 'Artist (optional)',
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    FilledButton.tonal(
                      onPressed: searching
                          ? null
                          : () async {
                              setDialogState(() {
                                searching = true;
                                errorText = null;
                              });
                              try {
                                results =
                                    await widget.controller.searchLrcLyrics(
                                  titleController.text,
                                  artistController.text,
                                );
                                if (results.isEmpty) {
                                  setDialogState(() {
                                    errorText =
                                        'No lyrics found. Try another title or artist.';
                                  });
                                }
                              } catch (_) {
                                setDialogState(() {
                                  errorText =
                                      'Search failed. Check your connection.';
                                });
                              } finally {
                                if (dialogContext.mounted) {
                                  setDialogState(() => searching = false);
                                }
                              }
                            },
                      child: const Text('Search LRCLIB'),
                    ),
                    if (searching)
                      const Padding(
                        padding: EdgeInsets.all(16),
                        child: Center(child: CircularProgressIndicator()),
                      ),
                    if (errorText != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Text(
                          errorText!,
                          style: TextStyle(color: theme.colorScheme.error),
                        ),
                      ),
                    if (results.isNotEmpty)
                      Flexible(
                        child: ListView(
                          shrinkWrap: true,
                          children: [
                            for (final result in results)
                              ListTile(
                                title: Text(result.trackName),
                                subtitle: Text(result.artistName),
                                onTap: () => Navigator.pop(
                                  dialogContext,
                                  result.displayLyricsText,
                                ),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Cancel'),
                ),
              ],
            );
          },
        );
      },
    );
    titleController.dispose();
    artistController.dispose();

    if (chosenText == null || chosenText.trim().isEmpty || !mounted) {
      return;
    }
    final aligned =
        alignReferenceLyrics(plainText: chosenText, existing: _edited);
    setState(() => _edited = aligned);
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(
        content: Text('Lyric text applied. Review the lines, then Save.'),
      ),
    );
  }

  Future<void> _save() async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    await widget.controller.saveLyricsOverride(widget.song.id, _edited);
    if (!mounted) {
      return;
    }
    messenger?.showSnackBar(
      SnackBar(content: Text('Lyrics saved for ${widget.song.title}')),
    );
    Navigator.pop(context);
  }

  Future<void> _reset() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Reset lyrics?'),
        content: const Text(
          'This discards your edits and restores the original timings and colors for this song.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Reset'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    await widget.controller.resetLyricsOverride(widget.song.id);
    if (!mounted) {
      return;
    }
    setState(() {
      _edited = List<LyricLine>.of(
        widget.controller.originalLyricsFor(widget.song.id),
      );
      _hasOverride = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final groups = _groupRanges(_edited);

    return SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Edit lyrics · ${widget.song.title}',
                    style: theme.textTheme.titleLarge,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (_hasOverride)
                  IconButton(
                    icon: const Icon(Icons.restart_alt),
                    tooltip: 'Reset to original lyrics',
                    onPressed: _reset,
                  ),
                IconButton(
                  icon: const Icon(Icons.cloud_download_outlined),
                  tooltip: 'Fetch lyric text from LRCLIB',
                  onPressed: _fetchLyrics,
                ),
                IconButton(
                  icon: const Icon(Icons.close),
                  tooltip: 'Close without saving',
                  onPressed: () => Navigator.pop(context),
                ),
                TextButton(onPressed: _save, child: const Text('Save')),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                const Text('Shift all:'),
                TextButton(
                  onPressed: () => _shiftAll(-0.5),
                  child: const Text('-0.5s'),
                ),
                TextButton(
                  onPressed: () => _shiftAll(-0.1),
                  child: const Text('-0.1s'),
                ),
                TextButton(
                  onPressed: () => _shiftAll(0.1),
                  child: const Text('+0.1s'),
                ),
                TextButton(
                  onPressed: () => _shiftAll(0.5),
                  child: const Text('+0.5s'),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                const Text('Char speed:'),
                TextButton(
                  onPressed: () => _applyCharSpeed(0.5),
                  child: const Text('0.5×'),
                ),
                TextButton(
                  onPressed: () => _applyCharSpeed(2),
                  child: const Text('2×'),
                ),
                TextButton(
                  onPressed: _showCharSpeedDialog,
                  child: const Text('Adjust…'),
                ),
              ],
            ),
          ),
          Expanded(
            child: groups.isEmpty
                ? const Center(child: Text('No lyric lines to edit.'))
                : ListView.builder(
                    itemCount: groups.length,
                    itemBuilder: (context, index) {
                      final group = groups[index];
                      final first = _edited[group.startIndex];
                      final segmentCount = group.endIndex - group.startIndex;
                      return ListTile(
                        leading: CircleAvatar(
                          radius: 9,
                          backgroundColor: lyricColor(
                            first.colorName,
                            fallback: theme.colorScheme.onSurface,
                          ),
                        ),
                        title: Text(
                          _groupText(group),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          'starts ${_formatTime(first.startTime)} · '
                          '$segmentCount segments · ${first.colorName}',
                        ),
                        trailing: const Icon(Icons.edit_outlined),
                        onTap: () => _editGroup(group),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
