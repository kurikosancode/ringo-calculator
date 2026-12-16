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

# Compare against hand-made timings (drift report)
python generate_timings.py song.mp3 --compare manual.json

# Options: --model {tiny,base,small,medium,large-v3}
#          --language en|tl|ja|... (default: auto-detect)
#          --min-newline-gap 0.8  (pause that starts a new display line)
```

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
