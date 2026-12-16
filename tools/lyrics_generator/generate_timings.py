#!/usr/bin/env python3
"""Generate lyric timing JSON from an MP3 (or wav) file.

Transcribes the song with faster-whisper word timestamps, then converts
words into the fragment format the app uses:

    [{"lyric": "Last ", "startTime": 0.0, "charDelay": 0.07,
      "newLine": true, "color": "black"}, ...]

One fragment per word. ``charDelay`` is estimated from the time available
until the next word. A fragment starts a new display line when it begins a
transcription segment or follows a pause of at least --min-newline-gap
seconds. Colors default to black; recolor lines afterwards in the app's
lyrics editor.

Examples:
    python generate_timings.py song.mp3
    python generate_timings.py folder_of_mp3s/ -o output/
    python generate_timings.py song.mp3 --compare manual.json
"""

import argparse
import difflib
import json
import re
import statistics
import sys
from pathlib import Path

from faster_whisper import WhisperModel


def _clamp(value, lo, hi):
    return max(lo, min(hi, value))


def _load_model(name, device, compute_type):
    print(f"Loading model '{name}' on {device} ({compute_type})...", flush=True)
    return WhisperModel(name, device=device, compute_type=compute_type)


def _transcribe_words(model, audio_path, language, vad=False):
    segments, info = model.transcribe(
        str(audio_path),
        language=language,
        word_timestamps=True,
        # VAD (Silero) is trained on speech and rejects sung vocals, which
        # silently yields zero words for songs. Off by default; --vad to try.
        vad_filter=vad,
        beam_size=5,
    )
    words = []
    for segment in segments:
        for index, word in enumerate(segment.words or []):
            text = word.word.strip()
            if not text:
                continue
            words.append(
                {
                    "text": text,
                    "start": float(word.start),
                    "end": float(word.end),
                    "segment_start": index == 0,
                }
            )
    return words, info


def _words_to_fragments(words, args):
    # Decide line breaks first so spaces can be appended correctly.
    new_lines = []
    for i, word in enumerate(words):
        if i == 0:
            new_lines.append(True)
            continue
        gap = word["start"] - words[i - 1]["end"]
        new_lines.append(word["segment_start"] or gap >= args.min_newline_gap)

    fragments = []
    for i, word in enumerate(words):
        if i + 1 < len(words):
            available = words[i + 1]["start"] - word["start"]
            if available <= 0:
                available = max(word["end"] - word["start"], 0.01)
            same_line_next = not new_lines[i + 1]
        else:
            available = max(word["end"] - word["start"], 0.01)
            same_line_next = False

        delay = _clamp(
            available / max(len(word["text"]), 1),
            args.char_delay_min,
            args.char_delay_max,
        )
        lyric = word["text"] + (" " if same_line_next else "")
        fragments.append(
            {
                "lyric": lyric,
                "startTime": round(word["start"], 3),
                "charDelay": round(delay, 4),
                "newLine": new_lines[i],
                "color": "black",
            }
        )
    return fragments


def _normalized_words(fragments):
    """Rebuild (word, startTime) pairs from fragments, merging pieces of a
    word that were split across fragments (as in hand-made files)."""
    chars = []
    for fragment in fragments:
        for ch in fragment.get("lyric", ""):
            chars.append((ch, float(fragment.get("startTime", 0.0))))
    words = []
    current = ""
    current_start = 0.0
    for ch, start in chars:
        if ch.isspace():
            if current:
                words.append((current, current_start))
                current = ""
        else:
            if not current:
                current_start = start
            current += ch
    if current:
        words.append((current, current_start))

    def normalize(word):
        return re.sub(r"[^\w']", "", word.lower())

    return [(normalize(w), s) for w, s in words if normalize(w)]


def _compare(generated, manual_path):
    manual = json.loads(Path(manual_path).read_text(encoding="utf-8"))
    gen_words = _normalized_words(generated)
    manual_words = _normalized_words(manual)
    gen_texts = [w for w, _ in gen_words]
    manual_texts = [w for w, _ in manual_words]

    matcher = difflib.SequenceMatcher(a=gen_texts, b=manual_texts, autojunk=False)
    diffs = []
    for block in matcher.get_matching_blocks():
        for offset in range(block.size):
            gen_start = gen_words[block.a + offset][1]
            manual_start = manual_words[block.b + offset][1]
            diffs.append(abs(gen_start - manual_start))

    if not diffs:
        print("Compare: no matching words found.")
        return
    within = sum(1 for d in diffs if d <= 0.25)
    print(
        "Compare vs manual: "
        f"{len(diffs)} matched words, "
        f"mean |err| {statistics.mean(diffs):.3f}s, "
        f"median {statistics.median(diffs):.3f}s, "
        f"max {max(diffs):.3f}s, "
        f"{within / len(diffs) * 100:.1f}% within 0.25s"
    )


def _collect_inputs(args):
    files = []
    for raw in args.inputs:
        path = Path(raw)
        if path.is_dir():
            files.extend(sorted(path.glob("*.mp3")))
            files.extend(sorted(path.glob("*.wav")))
        elif path.is_file():
            files.append(path)
        else:
            print(f"Not found: {path}", file=sys.stderr)
    return files


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("inputs", nargs="+", help="MP3/WAV file(s) or folder(s)")
    parser.add_argument(
        "-o", "--output-dir", default="output",
        help="Where to write <song>.json files (default: output/)",
    )
    parser.add_argument("--model", default="small", help="Whisper model (default: small)")
    parser.add_argument("--language", default=None, help="Language code, e.g. en, tl, ja (default: auto)")
    parser.add_argument("--device", default="cpu", choices=["cpu", "cuda"])
    parser.add_argument("--compute-type", default="int8")
    parser.add_argument("--min-newline-gap", type=float, default=0.8)
    parser.add_argument("--char-delay-min", type=float, default=0.03)
    parser.add_argument("--char-delay-max", type=float, default=0.15)
    parser.add_argument("--compare", default=None, help="Manual timing JSON to compare against (single file inputs)")
    parser.add_argument("--vad", action="store_true", help="Enable speech VAD filtering (not recommended for singing: it rejects sung vocals)")
    args = parser.parse_args()

    files = _collect_inputs(args)
    if not files:
        print("No audio files found.", file=sys.stderr)
        return 1

    output_dir = Path(args.output_dir)
    output_dir.mkdir(parents=True, exist_ok=True)
    model = _load_model(args.model, args.device, args.compute_type)

    for audio_path in files:
        print(f"Transcribing {audio_path} ...", flush=True)
        words, info = _transcribe_words(model, audio_path, args.language, vad=args.vad)
        if not words:
            print(f"  ! No words detected in {audio_path.name}; skipping.")
            continue
        fragments = _words_to_fragments(words, args)
        out_path = output_dir / (audio_path.stem + ".json")
        out_path.write_text(
            json.dumps(fragments, ensure_ascii=False, indent=2),
            encoding="utf-8",
        )
        print(
            f"  -> {out_path} "
            f"({len(fragments)} fragments, language={info.language} "
            f"p={info.language_probability:.2f}, audio {info.duration:.1f}s)"
        )
        if args.compare and len(files) == 1:
            _compare(fragments, args.compare)
    return 0


if __name__ == "__main__":
    sys.exit(main())
