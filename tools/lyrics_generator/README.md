# Lyrics generator

Transcribe a song and generate per-word lyric timings in the JSON fragment
format the app uses (`lyric`, `startTime`, `charDelay`, `newLine`, `color`).

## Setup

```powershell
pip install faster-whisper
```

(Python 3.11+. The first run downloads the Whisper model — `small` by
default, ~500 MB. CPU `int8` works without a GPU; pass `--device cuda
--compute-type float16` to use an NVIDIA card if CUDA libraries are present.)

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
`index.json`). After generating, the **calculator preview** at the bottom
scrub/plays the result exactly as the phone display will type it out —
load any existing timing JSON there too to check it.

## Notes

- Output lands in `output/` by default — review/listen first, then either
  copy the JSON into `assets/json/` (rename to match the MP3) or import it
  in the app via the song library import.
- Colors default to black; tweak lines afterwards with the in-app lyrics
  editor.
- Speech VAD is off by default (`--vad` to enable): the Silero voice
  activity detector is trained on speech and rejects sung vocals, which
  silently produces zero words for songs (verified on this repo's clips).
- Singing, backing vocals and reverb can cause misheard words and timing
  drift. `--compare` against a hand-made file shows typical error; a global
  shift can be applied afterwards in the editor ("Shift all").
