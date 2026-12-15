import 'package:flutter/material.dart';

/// One timed fragment of a song's lyrics.
///
/// A fragment is a word or a few characters. [newLine] marks the first
/// fragment of a new display line and [charDelay] is the delay between
/// characters while the fragment is typed out.
class LyricLine {
  const LyricLine({
    required this.lyric,
    required this.startTime,
    required this.charDelay,
    required this.newLine,
    required this.colorName,
  });

  final String lyric;
  final double startTime;
  final double charDelay;
  final bool newLine;
  final String colorName;

  factory LyricLine.fromJson(Map<String, dynamic> json) {
    final rawDelay = (json['charDelay'] as num?)?.toDouble() ?? 0.07;
    return LyricLine(
      lyric: json['lyric'] as String? ?? '',
      startTime: (json['startTime'] as num?)?.toDouble() ?? 0,
      charDelay: rawDelay <= 0 ? 0.07 : rawDelay,
      newLine: json['newLine'] as bool? ?? false,
      colorName: (json['color'] as String? ?? 'black').toLowerCase(),
    );
  }

  Map<String, dynamic> toJson() => {
        'lyric': lyric,
        'startTime': startTime,
        'charDelay': charDelay,
        'newLine': newLine,
        'color': colorName,
      };

  LyricLine copyWith({
    String? lyric,
    double? startTime,
    double? charDelay,
    bool? newLine,
    String? colorName,
  }) {
    return LyricLine(
      lyric: lyric ?? this.lyric,
      startTime: startTime ?? this.startTime,
      charDelay: charDelay ?? this.charDelay,
      newLine: newLine ?? this.newLine,
      colorName: colorName ?? this.colorName,
    );
  }
}

/// Maps the color names used in the lyrics files to real colors.
///
/// `black` is treated as "default text color" so it stays readable in dark
/// mode; every other name is an explicit color.
Color lyricColor(String name, {required Color fallback}) {
  switch (name.toLowerCase()) {
    case 'black':
      return fallback;
    case 'white':
      return Colors.white;
    case 'red':
      return Colors.red;
    case 'green':
      return Colors.green;
    case 'blue':
      return Colors.blue;
    case 'yellow':
      return Colors.yellow;
    case 'orange':
      return Colors.orange;
    case 'purple':
      return Colors.purple;
    case 'pink':
      return Colors.pink;
    default:
      return fallback;
  }
}
