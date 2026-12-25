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
import bisect
import datetime
import difflib
import json
import re
import shutil
import statistics
import sys
import urllib.parse
import urllib.request
from pathlib import Path

import numpy as np
from faster_whisper import WhisperModel


def _clamp(value, lo, hi):
    return max(lo, min(hi, value))


def _smooth_delays(delays):
    """Neighbor-average per-character delays so typing speed stays steady
    instead of jumping word to word (Whisper durations jitter on singing).
    Values stay within the input range (convex combinations)."""
    if len(delays) < 3:
        return list(delays)
    smoothed = []
    for i, delay in enumerate(delays):
        if i == 0:
            smoothed.append((2 * delay + delays[1]) / 3)
        elif i == len(delays) - 1:
            smoothed.append((delays[i - 1] + 2 * delay) / 3)
        else:
            smoothed.append(0.25 * delays[i - 1] + 0.5 * delay + 0.25 * delays[i + 1])
    return smoothed


def _normalize_word(word):
    return re.sub(r"[^\w']", "", word.lower())


def _format_title(stem):
    """you'll_be_safe_here -> You'll Be Safe Here (matches the Dart app)."""
    words = stem.replace("_", " ").split()
    return " ".join(w[:1].upper() + w[1:] for w in words if w)


def _strip_lrc(synced):
    lines = []
    for line in synced.splitlines():
        text = re.sub(r"^(\[\d{1,2}:\d{2}(?:\.\d+)?\])+\s*", "", line).strip()
        if text:
            lines.append(text)
    return "\n".join(lines)


def fetch_plain_lyrics(title, artist=None):
    """Best-effort plain-lyrics lookup on LRCLIB (no API key needed)."""
    params = {"q": f"{artist or ''} {title}".strip()}
    if artist:
        params["artist_name"] = artist
    url = "https://lrclib.net/api/search?" + urllib.parse.urlencode(params)
    request = urllib.request.Request(
        url, headers={"User-Agent": "ringo-calculator-lyrics-generator/1.0"}
    )
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            data = json.loads(response.read().decode("utf-8"))
    except Exception as error:  # network, HTTP, JSON — caller reports it
        print(f"  ! LRCLIB lookup failed: {error}")
        return None

    best_plain = None
    best_score = -1
    for item in data if isinstance(data, list) else []:
        plain = (item.get("plainLyrics") or "").strip()
        if not plain and item.get("syncedLyrics"):
            plain = _strip_lrc(item["syncedLyrics"])
        if not plain:
            continue
        score = 0
        if _normalize_word(item.get("trackName", "")) == _normalize_word(title):
            score += 2
        if artist and _normalize_word(item.get("artistName", "")) == _normalize_word(artist):
            score += 1
        if score > best_score:
            best_score = score
            best_plain = plain
    return best_plain


def align_reference(words, reference_text, args):
    """Time known reference words using transcribed word timestamps as
    anchors (difflib alignment); interpolate words without a match."""
    ref_lines = [line.split() for line in reference_text.splitlines()]
    ref_lines = [line for line in ref_lines if line]
    flat = [
        (line_index, word_index, word)
        for line_index, line in enumerate(ref_lines)
        for word_index, word in enumerate(line)
    ]
    if not flat or not words:
        return _words_to_fragments(words, args)

    ref_keys = [_normalize_word(w) for _, _, w in flat]
    tr_keys = [_normalize_word(w["text"]) for w in words]
    anchors = {}
    matcher = difflib.SequenceMatcher(a=ref_keys, b=tr_keys, autojunk=False)
    for block in matcher.get_matching_blocks():
        for offset in range(block.size):
            if ref_keys[block.a + offset]:
                matched = words[block.b + offset]
                anchors[block.a + offset] = (matched["start"], matched["end"])

    anchor_indexes = sorted(anchors)
    spacings = []
    for a, b in zip(anchor_indexes, anchor_indexes[1:]):
        if b > a:
            spacings.append((anchors[b][0] - anchors[a][0]) / (b - a))
    avg_spacing = statistics.median(spacings) if spacings else 0.35

    times = []
    for i in range(len(flat)):
        if i in anchors:
            times.append(anchors[i][0])
            continue
        pos = bisect.bisect_left(anchor_indexes, i)
        prev_i = anchor_indexes[pos - 1] if pos > 0 else None
        next_i = anchor_indexes[pos] if pos < len(anchor_indexes) else None
        if prev_i is not None and next_i is not None:
            frac = (i - prev_i) / (next_i - prev_i)
            times.append(anchors[prev_i][0] + frac * (anchors[next_i][0] - anchors[prev_i][0]))
        elif next_i is not None:
            times.append(max(0.0, anchors[next_i][0] - (next_i - i) * avg_spacing))
        elif prev_i is not None:
            times.append(anchors[prev_i][0] + (i - prev_i) * avg_spacing)
        else:
            times.append(i * avg_spacing)

    raw_delays = []
    same_line_nexts = []
    for idx, (line_index, word_index, word) in enumerate(flat):
        if idx + 1 < len(flat):
            gap = times[idx + 1] - times[idx]
            same_line_nexts.append(flat[idx + 1][0] == line_index)
        else:
            gap = 0
            same_line_nexts.append(False)
        # Duration-aware like _words_to_fragments: matched words know how
        # long they are sung; cap the span at the next word's start.
        span = gap
        anchor = anchors.get(idx)
        if anchor is not None:
            duration = anchor[1] - anchor[0]
            if duration > 0 and gap > 0:
                span = min(duration, gap)
            elif duration > 0:
                span = duration
        if span <= 0:
            span = avg_spacing
        raw_delays.append(
            _clamp(
                span / max(len(word), 1),
                args.char_delay_min,
                args.char_delay_max,
            )
        )

    delays = _smooth_delays(raw_delays)
    fragments = []
    for idx, (line_index, word_index, word) in enumerate(flat):
        fragments.append(
            {
                "lyric": word + (" " if same_line_nexts[idx] else ""),
                "startTime": round(
                    max(0.0, times[idx] - getattr(args, "lead_in", 0.0)), 3
                ),
                "charDelay": round(
                    _clamp(delays[idx], args.char_delay_min, args.char_delay_max), 4
                ),
                "newLine": word_index == 0,
                "color": "black",
            }
        )
    return fragments


def publish_song(library_dir, audio_path, fragments, title=None):
    """Copy MP3 + timing JSON into a cloud-library folder and update its
    index.json catalog. Returns the catalog entry."""
    library_dir = Path(library_dir)
    songs_dir = library_dir / "songs"
    json_dir = library_dir / "json"
    songs_dir.mkdir(parents=True, exist_ok=True)
    json_dir.mkdir(parents=True, exist_ok=True)

    stem = audio_path.stem
    dest = songs_dir / audio_path.name
    if audio_path.resolve() != dest.resolve():
        shutil.copy2(audio_path, dest)
    (json_dir / f"{stem}.json").write_text(
        json.dumps(fragments, ensure_ascii=False, indent=2), encoding="utf-8"
    )

    index_path = library_dir / "index.json"
    entries = []
    if index_path.is_file():
        try:
            loaded = json.loads(index_path.read_text(encoding="utf-8"))
            if isinstance(loaded, list):
                entries = loaded
        except Exception:
            entries = []
    entry = {
        "id": stem,
        "title": title or _format_title(stem),
        "mp3": f"songs/{audio_path.name}",
        "json": f"json/{stem}.json",
        "updatedAt": datetime.date.today().isoformat(),
    }
    entries = [e for e in entries if e.get("id") != stem] + [entry]
    entries.sort(key=lambda e: e.get("title", "").lower())
    index_path.write_text(
        json.dumps(entries, ensure_ascii=False, indent=2), encoding="utf-8"
    )
    return entry


def _load_model(name, device, compute_type):
    print(f"Loading model '{name}' on {device} ({compute_type})...", flush=True)
    return WhisperModel(name, device=device, compute_type=compute_type)


def _needs_manual_decode():
    """True when the installed PyAV dropped the `metadata_errors` kwarg.

    PyAV 19 removed `metadata_errors` from `av.open`, but faster-whisper
    (<= 1.2.1) passes it unconditionally when decoding from a path, which
    raises TypeError. Passing a decoded numpy array bypasses that code.
    """
    try:
        import av
    except ImportError:
        return False
    return "metadata_errors" not in (av.open.__doc__ or "")


def _decode_audio_array(audio_path):
    """Decode audio to mono 16 kHz float32 samples via PyAV directly.

    Mirrors faster-whisper's decode_audio (s16 resample, then /32768)
    without using the removed `metadata_errors` keyword.
    """
    import av

    resampler = av.audio.resampler.AudioResampler(
        format="s16", layout="mono", rate=16000
    )
    chunks = []
    with av.open(str(audio_path), mode="r") as container:
        for frame in container.decode(audio=0):
            for resampled in resampler.resample(frame):
                chunks.append(resampled.to_ndarray().reshape(-1))
        for resampled in resampler.resample(None):
            chunks.append(resampled.to_ndarray().reshape(-1))
    if not chunks:
        return np.empty(0, dtype=np.float32)
    return np.concatenate(chunks).astype(np.float32) / 32768.0


def _transcribe_words(model, audio_path, language, vad=False):
    audio_input = (
        _decode_audio_array(audio_path)
        if _needs_manual_decode()
        else str(audio_path)
    )
    segments, info = model.transcribe(
        audio_input,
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
    lead_in = getattr(args, "lead_in", 0.0)
    # Decide line breaks first so spaces can be appended correctly.
    new_lines = []
    for i, word in enumerate(words):
        if i == 0:
            new_lines.append(True)
            continue
        gap = word["start"] - words[i - 1]["end"]
        new_lines.append(word["segment_start"] or gap >= args.min_newline_gap)

    raw_delays = []
    same_line_nexts = []
    for i, word in enumerate(words):
        # Char delay is based on how long the word is actually sung
        # (end - start), capped so typing finishes by the next word.
        duration = word["end"] - word["start"]
        if i + 1 < len(words):
            gap = words[i + 1]["start"] - word["start"]
            if duration > 0 and gap > 0:
                available = min(duration, gap)
            elif gap > 0:
                available = gap
            else:
                available = max(duration, 0.01)
            same_line_nexts.append(not new_lines[i + 1])
        else:
            available = max(duration, 0.01)
            same_line_nexts.append(False)

        raw_delays.append(
            _clamp(
                available / max(len(word["text"]), 1),
                args.char_delay_min,
                args.char_delay_max,
            )
        )

    delays = _smooth_delays(raw_delays)
    fragments = []
    for i, word in enumerate(words):
        lyric = word["text"] + (" " if same_line_nexts[i] else "")
        fragments.append(
            {
                "lyric": lyric,
                "startTime": round(max(0.0, word["start"] - lead_in), 3),
                "charDelay": round(
                    _clamp(delays[i], args.char_delay_min, args.char_delay_max), 4
                ),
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
    parser.add_argument("--lead-in", type=float, default=0.08, help="Seconds to show each word early (Whisper timestamps land on the vowel, after the consonant onset)")
    parser.add_argument("--compare", default=None, help="Manual timing JSON to compare against (single file inputs)")
    parser.add_argument("--vad", action="store_true", help="Enable speech VAD filtering (not recommended for singing: it rejects sung vocals)")
    parser.add_argument("--lyrics", default=None, help="Reference lyric text file: output uses these exact words/lines, timed by aligning to the transcription")
    parser.add_argument("--fetch-lyrics", action="store_true", help="Fetch reference lyrics from LRCLIB by --title/--artist or filename")
    parser.add_argument("--title", default=None, help="Song title for --fetch-lyrics / publish catalog")
    parser.add_argument("--artist", default=None, help="Artist for --fetch-lyrics")
    parser.add_argument("--publish-to", default=None, help="Cloud library folder: copy MP3+JSON there and update its index.json")
    args = parser.parse_args()

    files = _collect_inputs(args)
    if not files:
        print("No audio files found.", file=sys.stderr)
        return 1

    output_dir = Path(args.output_dir)
    output_dir.mkdir(parents=True, exist_ok=True)

    reference_from_file = None
    if args.lyrics:
        reference_from_file = Path(args.lyrics).read_text(
            encoding="utf-8", errors="replace"
        )

    model = _load_model(args.model, args.device, args.compute_type)

    for audio_path in files:
        print(f"Transcribing {audio_path} ...", flush=True)
        words, info = _transcribe_words(model, audio_path, args.language, vad=args.vad)
        if not words:
            print(f"  ! No words detected in {audio_path.name}; skipping.")
            continue

        reference_text = reference_from_file
        if reference_text is None and args.fetch_lyrics:
            title = args.title or _format_title(audio_path.stem)
            print(f"  Fetching lyrics for '{title}' from LRCLIB ...", flush=True)
            reference_text = fetch_plain_lyrics(title, args.artist)
            if not reference_text:
                print("  ! No lyrics found on LRCLIB; using transcription only.")

        if reference_text:
            fragments = align_reference(words, reference_text, args)
        else:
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
        if args.publish_to:
            entry = publish_song(
                Path(args.publish_to),
                audio_path,
                fragments,
                title=args.title or _format_title(audio_path.stem),
            )
            print(f"  -> published to cloud library as '{entry['title']}'")
        if args.compare and len(files) == 1:
            _compare(fragments, args.compare)
    return 0


if __name__ == "__main__":
    sys.exit(main())
