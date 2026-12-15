import 'dart:math' as math;

import '../models/lyric_line.dart';

/// What the calculator display shows at a given playback position.
class LyricsFrame {
  const LyricsFrame({
    required this.displayText,
    required this.colorName,
    required this.currentLineIndex,
    required this.finished,
  });

  final String displayText;
  final String colorName;
  final int currentLineIndex;
  final bool finished;

  static const empty = LyricsFrame(
    displayText: '',
    colorName: 'black',
    currentLineIndex: 0,
    finished: false,
  );
}

/// Computes the typed-out lyrics text for [position] seconds into the song.
///
/// This is a pure function of the position, so pausing, seeking and changing
/// the playback speed all work without any timers drifting out of sync.
LyricsFrame lyricsFrameAt(
  List<LyricLine> lines,
  double position, {
  double typingSpeed = 1,
}) {
  final effectiveSpeed = typingSpeed.clamp(0.5, 2.0).toDouble();
  if (lines.isEmpty) {
    return LyricsFrame.empty;
  }

  var index = -1;
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].startTime <= position) {
      index = i;
    } else {
      break;
    }
  }
  if (index < 0) {
    return LyricsFrame(
      displayText: '',
      colorName: lines.first.colorName,
      currentLineIndex: 0,
      finished: false,
    );
  }

  // Find the first fragment of the display line that contains [index].
  var lineStart = index;
  while (lineStart > 0 && !lines[lineStart].newLine) {
    lineStart--;
  }

  final buffer = StringBuffer();
  for (var i = lineStart; i < index; i++) {
    buffer.write(lines[i].lyric);
  }

  final current = lines[index];
  final elapsed = position - current.startTime;
  final effectiveDelay = current.charDelay / effectiveSpeed;
  final chars = elapsed < 0 ? 0 : (elapsed / effectiveDelay).floor() + 1;
  final visible = chars.clamp(0, current.lyric.length);
  buffer.write(current.lyric.substring(0, visible));

  return LyricsFrame(
    displayText: buffer.toString(),
    colorName: current.colorName,
    currentLineIndex: index,
    finished: index == lines.length - 1 && visible >= current.lyric.length,
  );
}

/// A full lyric line (fragments merged) used by the karaoke panel.
class KaraokeLine {
  const KaraokeLine({
    required this.text,
    required this.startTime,
    required this.colorName,
  });

  final String text;
  final double startTime;
  final String colorName;
}

/// Merges timed fragments into full lines, using [LyricLine.newLine] as the
/// line boundaries.
List<KaraokeLine> groupKaraokeLines(List<LyricLine> lines) {
  final result = <KaraokeLine>[];
  final buffer = StringBuffer();
  var startTime = 0.0;
  var colorName = 'black';

  void flush() {
    final text = buffer.toString().trimRight();
    buffer.clear();
    if (text.isEmpty) {
      return;
    }
    result.add(
      KaraokeLine(text: text, startTime: startTime, colorName: colorName),
    );
  }

  for (final line in lines) {
    if (line.newLine && buffer.isNotEmpty) {
      flush();
    }
    if (buffer.isEmpty) {
      startTime = line.startTime;
      colorName = line.colorName;
    }
    buffer.write(line.lyric);
  }
  flush();
  return result;
}

/// Index of the karaoke line being sung at [position], or -1 before the
/// first line starts.
int karaokeIndexAt(List<KaraokeLine> lines, double position) {
  var index = -1;
  for (var i = 0; i < lines.length; i++) {
    if (lines[i].startTime <= position) {
      index = i;
    } else {
      break;
    }
  }
  return math.max(index, -1);
}
