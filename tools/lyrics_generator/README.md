# Lyrics generator

Transcribe a song and generate per-word lyric timings in the JSON fragment
format the app uses (`lyric`, `startTime`, `charDelay`, `newLine`, `color`).

## Setup

```powershell
pip install faster-whisper pygame yt-dlp
```

On Linux (optional but recommended: a venv, plus system `ffmpeg` and
`python3-tk` for the GUI — `sudo apt install ffmpeg python3-venv python3-tk`):

```bash
python3 -m venv .venv
.venv/bin/pip install faster-whisper pygame yt-dlp
.venv/bin/python gui.py            # or generate_timings.py ...
```

If pip tries to build `pygame` from source (no wheel for very new Pythons
such as 3.14, and no SDL2 dev libraries installed), use the `pygame-ce`
drop-in instead — same `import pygame`, just install it separately:
`.venv/bin/pip install faster-whisper yt-dlp pygame-ce`.

(Python 3.11+. The first run downloads the Whisper model — `small` by
default, ~500 MB. CPU `int8` works without a GPU; pass `--device cuda
--compute-type float16` to use an NVIDIA card if CUDA libraries are present.
`pygame` powers preview audio; `yt-dlp` powers the GUI's online fetch —
YouTube downloads also need Node.js installed (on PATH, or in
`~/.local/bin`) for format deciphering, otherwise they fail with
HTTP 403; the GUI also retries with the `visionos` player client when
the default client mix is blocked with 403.)

## Usage

```powershell
# One song -> output/<song>.json
python generate_timings.py C:\path\to\song.mp3

# A whole folder of MP3s
python generate_timings.py C:\path\to\songs\ -o output\

# Use known lyric text: exact wording/lines, timed by aligning the
# transcription to your words
python generate_timings.py song.mp3 --lyrics lyrics.txt

# Auto-fetch the lyric text from LRCLIB (by filename, or --title/--artist)
python generate_timings.py song.mp3 --fetch-lyrics

# Generate AND publish into a local clone of the cloud library repo
# (copies MP3 + JSON there and updates index.json; then git push it —
# installed apps pick the song up via Sync, no APK rebuild)
python generate_timings.py song.mp3 --publish-to C:\path\to\ringo-calculator-library

# Compare against hand-made timings (drift report)
python generate_timings.py song.mp3 --compare manual.json

# Options: --model {tiny,base,small,medium,large-v3}
#          --language en|tl|ja|... (default: auto-detect)
#          --min-newline-gap 0.8  (pause that starts a new display line)
```

## GUI

`python gui.py` opens a desktop window (there is also a desktop shortcut
`.bat` that launches it): pick MP3s, choose model/language/device, then
either paste lyric text directly into the box, load a `.txt`, or **Fetch**
it from LRCLIB — the box stays editable, so delete lines that aren't in
your MP3 clip (e.g. short excerpts) before generating. Tick *Use this text
as reference* to time your exact words/lines by alignment. An optional
checkbox also publishes into a cloud library folder (updates its
`index.json`). A **Fetch a song online** section downloads the first
YouTube result as MP3 (via yt-dlp; Node.js on PATH avoids HTTP 403s) into
a chosen folder and adds it to the song list. The selected song can be
auditioned with the trim player (Play/Pause + scrub slider) and trimmed
to a start/end range with ffmpeg — use **Set start**/**Set end** while
scrubbing to capture the exact moments, handy for making short clips
like the bundled ones.

The window is two panes: controls on the left (scrollable), and on the
right a **calculator preview** — plays the song with the display typing in
sync (scrub/pause like a media player; load any timing JSON there too) —
plus a **fragment editor**: select any generated fragment to change its
lyric text, start time, per-character delay, new-line flag or color (with
±0.1s nudge buttons), add/delete fragments, or sort by time. Changes
update the preview instantly; field edits **auto-apply** when you leave
the field or select another row (no Apply click needed — **Save JSON**
persists). **Char speed (all)** scales every fragment's charDelay at once
(`>1` types faster, `<1` slower; range 0.25–4.00), **All delays =** sets
every fragment to one uniform delay, and **Shift all / Shift from line /
Shift before line** move timings globally, from the selected line onward,
or only before it — companions to **Smooth** delays. While the preview
plays (or is scrubbed), the fragment at the playhead is highlighted blue
in the editor (distinct from the amber selection); clicking the preview
display selects that fragment, and double-clicking a row seeks the
playhead to it (toggle *Play on double-click in editor* to also play).
Ctrl/Shift-click or dragging selects multiple rows — **Delete** and
**Duplicate** act on the whole selection, and field edits apply to all
selected rows *per changed attribute*: only the delay/color/new-line
values you actually change are stamped onto every selected row (other
attributes keep each row's own values), start time shifts every selected
row by the first row's delta, and lyric text goes to the first row only.
The selection is preserved across commits. **Publish** sends the edited
MP3 + timings to the cloud library folder (updates `index.json`) and
automatically commits + pushes that repo, so the song is live in the
app's Sync right away. Publishing a song whose MP3 filename already
exists in the library **replaces** that entry (no duplicate), so to edit
an uploaded song: **From library...** in the Songs section → pick the
MP3 → tweak timings → **Publish**. Mouse-wheel scrolling works over any pane (left
controls, editor, text boxes). Shortcuts: `Space` preview play/pause,
`Ctrl+D` stage a duplicate (Apply/edit to insert), `Ctrl+Z` undo,
`Delete` remove fragment, `↑/↓` move between fragments. The trim player
has a waveform strip — click it to seek. Model/language/folders/toggles
and window size are remembered in `gui_prefs.json` between launches.

On Linux, `./install-desktop-shortcut.sh` creates start-menu and Desktop
launchers ("Ringo Lyrics Generator") using the transparent app icon and
the venv python when present.

## Notes

- Output lands in `output/` by default — review/listen first, then either
  copy the JSON into `assets/json/` (rename to match the MP3) or import it
  in the app via the song library import.
- Colors default to black; tweak lines afterwards with the in-app lyrics
  editor or the GUI's fragment editor.
- Per-character delay is based on how long each word is actually sung
  (Whisper end−start), capped so typing finishes by the next word — not
  just the gap until the next word. Delays are neighbor-smoothed so the
  typing speed stays steady; if a song still feels early/late overall,
  use the GUI editor's **Shift all** (or re-run with adjusted timings).
  A small **lead-in** (default 0.08s, `--lead-in` / GUI field) shows each
  word slightly early, compensating for Whisper timestamps landing on the
  vowel rather than the consonant onset — set it to 0 to match raw
  timestamps exactly.
- Speech VAD is off by default (`--vad` to enable): the Silero voice
  activity detector is trained on speech and rejects sung vocals, which
  silently produces zero words for songs (verified on this repo's clips).
- Singing, backing vocals and reverb can cause misheard words and timing
  drift. `--compare` against a hand-made file shows typical error; a global
  shift can be applied afterwards in the editor ("Shift all").
- PyAV 19 removed the `metadata_errors` keyword that faster-whisper
  (<= 1.2.1) passes when decoding from a path (`TypeError` on transcribe).
  The generator detects this and decodes audio itself (16 kHz mono numpy
  array), so no dependency pin is needed.
