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

/// Returns [lines] with every fragment's [LyricLine.charDelay] scaled by
/// `1 / speed`: `speed` above 1 types faster (shorter delays), below 1
/// slower. The speed is clamped to 0.25–4.0 (non-finite values fall back
/// to 1.0) and each resulting delay to 0.005–1.0 seconds per character.
List<LyricLine> scaleCharDelays(List<LyricLine> lines, double speed) {
  final effectiveSpeed =
      speed.isFinite ? speed.clamp(0.25, 4.0).toDouble() : 1.0;
  return [
    for (final line in lines)
      line.copyWith(
        charDelay:
            (line.charDelay / effectiveSpeed).clamp(0.005, 1.0).toDouble(),
      ),
  ];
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

// ---------------------------------------------------------------------------
// Reference-text alignment (used by the LRCLIB fetch in the lyrics editor)
// ---------------------------------------------------------------------------

class _TimedWord {
  const _TimedWord(this.text, this.start);

  final String text;
  final double start;
}

/// Rebuilds whole words (with start times) from timing fragments, merging
/// word pieces that were split across fragments.
List<_TimedWord> _wordsFromFragments(List<LyricLine> fragments) {
  final words = <_TimedWord>[];
  final buffer = StringBuffer();
  var start = 0.0;

  void flush() {
    if (buffer.isNotEmpty) {
      words.add(_TimedWord(buffer.toString(), start));
      buffer.clear();
    }
  }

  for (final fragment in fragments) {
    for (final char in fragment.lyric.split('')) {
      if (char == ' ' || char == '\n' || char == '\t') {
        flush();
      } else {
        if (buffer.isEmpty) {
          start = fragment.startTime;
        }
        buffer.write(char);
      }
    }
  }
  flush();
  return words;
}

String _normalizeWordKey(String word) =>
    word.toLowerCase().replaceAll(RegExp(r"[^\w']"), '');

/// Times [plainText] (one lyric line per source line) using [existing]
/// timings as anchors: words that also occur in the existing timings keep
/// their start times, the rest are interpolated. Returns fragments in the
/// app format, or [existing] unchanged when alignment is impossible.
List<LyricLine> alignReferenceLyrics({
  required String plainText,
  required List<LyricLine> existing,
}) {
  final refLines = plainText
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .map((line) => line.split(RegExp(r'\s+')))
      .toList();
  final existingWords = _wordsFromFragments(existing);
  if (refLines.isEmpty || existingWords.isEmpty) {
    return existing;
  }

  final flat = <({int line, int wordInLine, String text})>[];
  for (var li = 0; li < refLines.length; li++) {
    for (var wi = 0; wi < refLines[li].length; wi++) {
      flat.add((line: li, wordInLine: wi, text: refLines[li][wi]));
    }
  }

  final refKeys = flat.map((w) => _normalizeWordKey(w.text)).toList();
  final existingKeys =
      existingWords.map((w) => _normalizeWordKey(w.text)).toList();

  // Longest-common-subsequence alignment on normalized words.
  final n = refKeys.length;
  final m = existingKeys.length;
  final dp = List.generate(n + 1, (_) => List<int>.filled(m + 1, 0));
  for (var i = n - 1; i >= 0; i--) {
    for (var j = m - 1; j >= 0; j--) {
      dp[i][j] = refKeys[i] == existingKeys[j] && refKeys[i].isNotEmpty
          ? dp[i + 1][j + 1] + 1
          : math.max(dp[i + 1][j], dp[i][j + 1]);
    }
  }
  final anchors = <int, double>{};
  var i = 0;
  var j = 0;
  while (i < n && j < m) {
    if (refKeys[i] == existingKeys[j] && refKeys[i].isNotEmpty) {
      anchors[i] = existingWords[j].start;
      i++;
      j++;
    } else if (dp[i + 1][j] >= dp[i][j + 1]) {
      i++;
    } else {
      j++;
    }
  }
  if (anchors.isEmpty) {
    return existing;
  }

  final anchorIndexes = anchors.keys.toList()..sort();
  final spacings = <double>[];
  for (var k = 0; k + 1 < anchorIndexes.length; k++) {
    final a = anchorIndexes[k];
    final b = anchorIndexes[k + 1];
    if (b > a) {
      spacings.add((anchors[b]! - anchors[a]!) / (b - a));
    }
  }
  spacings.sort();
  final avgSpacing = spacings.isEmpty ? 0.35 : spacings[spacings.length ~/ 2];

  final times = List<double>.filled(flat.length, 0);
  var pointer = 0;
  for (var index = 0; index < flat.length; index++) {
    while (pointer < anchorIndexes.length && anchorIndexes[pointer] < index) {
      pointer++;
    }
    final anchored = anchors[index];
    if (anchored != null) {
      times[index] = anchored;
      continue;
    }
    final nextIndex =
        pointer < anchorIndexes.length ? anchorIndexes[pointer] : null;
    final prevIndex = pointer > 0 ? anchorIndexes[pointer - 1] : null;
    if (prevIndex != null && nextIndex != null) {
      final frac = (index - prevIndex) / (nextIndex - prevIndex);
      times[index] = anchors[prevIndex]! +
          frac * (anchors[nextIndex]! - anchors[prevIndex]!);
    } else if (nextIndex != null) {
      times[index] =
          math.max(0, anchors[nextIndex]! - (nextIndex - index) * avgSpacing);
    } else if (prevIndex != null) {
      times[index] = anchors[prevIndex]! + (index - prevIndex) * avgSpacing;
    } else {
      times[index] = index * avgSpacing;
    }
  }

  return [
    for (var index = 0; index < flat.length; index++)
      LyricLine(
        lyric: flat[index].text +
            (index + 1 < flat.length && flat[index + 1].line == flat[index].line
                ? ' '
                : ''),
        startTime: math.max(0, times[index]),
        charDelay: _alignedDelay(
          index + 1 < flat.length
              ? times[index + 1] - times[index]
              : avgSpacing,
          flat[index].text.length,
          avgSpacing,
        ),
        newLine: flat[index].wordInLine == 0,
        colorName: 'black',
      ),
  ];
}

double _alignedDelay(double available, int length, double fallback) {
  final span = available > 0 ? available : fallback;
  return (span / math.max(length, 1)).clamp(0.03, 0.15).toDouble();
}
