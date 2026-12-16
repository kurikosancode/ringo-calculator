import 'package:flutter_test/flutter_test.dart';
import 'package:ringo_calculator/logic/lyrics_engine.dart';
import 'package:ringo_calculator/models/lyric_line.dart';

LyricLine line(
  String lyric,
  double start, {
  double delay = 0.1,
  bool newLine = false,
  String color = 'black',
}) {
  return LyricLine(
    lyric: lyric,
    startTime: start,
    charDelay: delay,
    newLine: newLine,
    colorName: color,
  );
}

void main() {
  final lines = [
    line('Hello ', 0, newLine: true),
    line('world', 1),
    line('Second ', 2, newLine: true, color: 'red'),
    line('line', 3),
  ];

  test('nothing before the first line', () {
    expect(lyricsFrameAt(lines, -1).displayText, '');
    expect(lyricsFrameAt(const [], 5).displayText, '');
  });

  test('types characters over time', () {
    expect(lyricsFrameAt(lines, 0.15).displayText, 'He');
    expect(lyricsFrameAt(lines, 0.25).displayText, 'Hel');
  });

  test('typing speed scales the character delay', () {
    expect(
      lyricsFrameAt(lines, 0.19, typingSpeed: 2).displayText,
      'Hell',
    );
    expect(
      lyricsFrameAt(lines, 0.15, typingSpeed: 0.5).displayText,
      'H',
    );
  });

  test('alignReferenceLyrics applies reference words and lines', () {
    final existing = [
      line('Hel', 0, newLine: true),
      line('lo ', 0.3),
      line('world', 1.0),
    ];
    final aligned = alignReferenceLyrics(
      plainText: 'Hello there\nNew line',
      existing: existing,
    );

    final texts = aligned.map((l) => l.lyric.trim()).toList();
    expect(texts, ['Hello', 'there', 'New', 'line']);
    // Matched word keeps its anchored start time.
    expect(aligned.first.startTime, 0);
    // Reference line breaks become newLine flags.
    expect(aligned[0].newLine, isTrue);
    expect(aligned[2].newLine, isTrue);
    expect(aligned[1].newLine, isFalse);
    // Interpolated starts stay ordered and within the existing span-ish.
    expect(aligned[1].startTime, greaterThan(0));
    expect(aligned[3].startTime, greaterThan(aligned[2].startTime));
  });

  test('appends fragments of the same display line', () {
    expect(lyricsFrameAt(lines, 1.0).displayText, 'Hello w');
  });

  test('newLine resets the display', () {
    expect(lyricsFrameAt(lines, 2.0).displayText, 'S');
  });

  test('color follows the current fragment', () {
    expect(lyricsFrameAt(lines, 2.0).colorName, 'red');
    expect(lyricsFrameAt(lines, 0.0).colorName, 'black');
  });

  test('finished only at the end of the last line', () {
    expect(lyricsFrameAt(lines, 3.0).finished, isFalse);
    expect(lyricsFrameAt(lines, 3.5).finished, isTrue);
  });

  test('karaoke grouping merges fragments into full lines', () {
    final groups = groupKaraokeLines(lines);
    expect(groups.map((g) => g.text).toList(), ['Hello world', 'Second line']);
    expect(groups[1].colorName, 'red');
  });

  test('karaoke index follows the position', () {
    final groups = groupKaraokeLines(lines);
    expect(karaokeIndexAt(groups, -1), -1);
    expect(karaokeIndexAt(groups, 0.5), 0);
    expect(karaokeIndexAt(groups, 2.5), 1);
  });
}
