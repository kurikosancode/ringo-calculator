#!/usr/bin/env python3
"""Desktop GUI for the Ringo lyrics generator.

Pick MP3(s), optionally paste/load/fetch lyric text (editable — delete
lines that aren't in your clip), hit Generate — timing JSON lands in the
output folder, optionally published straight into the cloud library
folder. The preview pane shows exactly how the generated line will type
out in the calculator display; scrub or play it back before you commit.

Run via the desktop shortcut / .bat, or:  python gui.py
"""

import json
import queue
import sys
import threading
import traceback
import types
from pathlib import Path

import tkinter as tk
from tkinter import filedialog, messagebox, ttk

SCRIPT_DIR = Path(__file__).resolve().parent
PROJECT_ROOT = SCRIPT_DIR.parents[1]
sys.path.insert(0, str(SCRIPT_DIR))

from generate_timings import (  # noqa: E402
    _format_title,
    _load_model,
    _transcribe_words,
    _words_to_fragments,
    align_reference,
    fetch_plain_lyrics,
    publish_song,
)

DEFAULT_LIBRARY = PROJECT_ROOT.parent / "ringo-calculator-library"

_COLOR_HEX = {
    "black": "#212121",
    "red": "#d32f2f",
    "orange": "#e65100",
    "yellow": "#f9a825",
    "green": "#2e7d32",
    "blue": "#1565c0",
    "purple": "#6a1b9a",
    "pink": "#c2185b",
    "white": "#757575",  # preview background is light; keep it visible
}


def preview_frame_at(fragments, position):
    """Mirror of the app's lyrics engine: the display text at `position`
    seconds — only the current line, typed character by character."""
    if not fragments:
        return "", "black"
    index = -1
    for i, fragment in enumerate(fragments):
        if fragment.get("startTime", 0.0) <= position:
            index = i
        else:
            break
    if index < 0:
        return "", fragments[0].get("color", "black")

    start = index
    while start > 0 and not fragments[start].get("newLine", False):
        start -= 1
    text = "".join(
        frag.get("lyric", "") for frag in fragments[start:index]
    )
    current = fragments[index]
    delay = current.get("charDelay", 0.07) or 0.07
    elapsed = position - current.get("startTime", 0.0)
    chars = 0 if elapsed < 0 else int(elapsed / delay) + 1
    lyric = current.get("lyric", "")
    text += lyric[: max(0, min(chars, len(lyric)))]
    return text, current.get("color", "black")


def _preview_duration(fragments):
    if not fragments:
        return 0.0
    last = fragments[-1]
    delay = last.get("charDelay", 0.07) or 0.07
    return last.get("startTime", 0.0) + delay * len(last.get("lyric", "")) + 1.0


class GeneratorApp(tk.Tk):
    def __init__(self):
        super().__init__()
        self.title("Ringo Lyrics Generator")
        self.geometry("780x720")
        self.minsize(680, 620)
        self.files = []
        self._queue = queue.Queue()
        self._running = False
        self._preview_fragments = []
        self._preview_duration = 0.0
        self._preview_playing = False
        self._preview_after = None
        self._build_ui()
        self.after(100, self._poll_queue)

    # ---------- UI ----------
    def _build_ui(self):
        pad = {"padx": 10, "pady": 4}

        files_frame = ttk.LabelFrame(self, text="Songs (MP3 / WAV)")
        files_frame.pack(fill="x", **pad)
        self.file_list = tk.Listbox(files_frame, height=4)
        self.file_list.pack(side="left", fill="x", expand=True, padx=6, pady=6)
        buttons = ttk.Frame(files_frame)
        buttons.pack(side="left", padx=6)
        ttk.Button(buttons, text="Add files...", command=self._add_files).pack(fill="x", pady=2)
        ttk.Button(buttons, text="Add folder...", command=self._add_folder).pack(fill="x", pady=2)
        ttk.Button(buttons, text="Remove", command=self._remove_selected).pack(fill="x", pady=2)

        out_frame = ttk.LabelFrame(self, text="Output folder (timing JSON)")
        out_frame.pack(fill="x", **pad)
        self.output_var = tk.StringVar(value=str(SCRIPT_DIR / "output"))
        ttk.Entry(out_frame, textvariable=self.output_var).pack(side="left", fill="x", expand=True, padx=6, pady=6)
        ttk.Button(out_frame, text="Browse...", command=self._browse_output).pack(side="left", padx=6)

        opts = ttk.LabelFrame(self, text="Transcription")
        opts.pack(fill="x", **pad)
        ttk.Label(opts, text="Model:").grid(row=0, column=0, padx=6, pady=4, sticky="e")
        self.model_var = tk.StringVar(value="small")
        ttk.Combobox(
            opts, textvariable=self.model_var, state="readonly", width=12,
            values=["tiny", "base", "small", "medium", "large-v3"],
        ).grid(row=0, column=1, padx=6, pady=4, sticky="w")
        ttk.Label(opts, text="Language:").grid(row=0, column=2, padx=6, pady=4, sticky="e")
        self.language_var = tk.StringVar()
        ttk.Entry(opts, textvariable=self.language_var, width=14).grid(row=0, column=3, padx=6, pady=4, sticky="w")
        ttk.Label(opts, text="(blank = auto)").grid(row=0, column=4, padx=2, pady=4, sticky="w")
        ttk.Label(opts, text="Device:").grid(row=1, column=0, padx=6, pady=4, sticky="e")
        self.device_var = tk.StringVar(value="cpu")
        ttk.Combobox(
            opts, textvariable=self.device_var, state="readonly", width=12,
            values=["cpu", "cuda"],
        ).grid(row=1, column=1, padx=6, pady=4, sticky="w")

        ref = ttk.LabelFrame(
            self,
            text="Lyrics text (optional — exact wording & line breaks, timed by alignment)",
        )
        ref.pack(fill="x", **pad)
        self.use_reference_var = tk.BooleanVar(value=False)
        ttk.Checkbutton(
            ref,
            text="Use this text as reference (paste below, load a .txt, or fetch — then edit freely, e.g. delete lines that aren't in your clip)",
            variable=self.use_reference_var,
        ).pack(anchor="w", padx=8, pady=2)
        self.lyrics_text = tk.Text(ref, height=7, wrap="word", font=("Consolas", 10))
        self.lyrics_text.pack(fill="x", padx=8, pady=2)
        ref_buttons = ttk.Frame(ref)
        ref_buttons.pack(fill="x", padx=8, pady=2)
        ttk.Button(ref_buttons, text="Load .txt...", command=self._load_lyrics_file).pack(side="left", padx=2)
        ttk.Button(ref_buttons, text="Clear", command=self._clear_lyrics).pack(side="left", padx=2)
        ttk.Label(ref_buttons, text="Fetch from LRCLIB — Title:").pack(side="left", padx=(14, 2))
        self.title_var = tk.StringVar()
        ttk.Entry(ref_buttons, textvariable=self.title_var, width=20).pack(side="left", padx=2)
        ttk.Label(ref_buttons, text="Artist:").pack(side="left", padx=(6, 2))
        self.artist_var = tk.StringVar()
        ttk.Entry(ref_buttons, textvariable=self.artist_var, width=16).pack(side="left", padx=2)
        ttk.Button(ref_buttons, text="Fetch", command=self._fetch_into_box).pack(side="left", padx=4)

        pub = ttk.LabelFrame(self, text="Cloud library")
        pub.pack(fill="x", **pad)
        self.publish_var = tk.BooleanVar(value=False)
        row = ttk.Frame(pub)
        row.pack(fill="x", padx=6, pady=4)
        ttk.Checkbutton(
            row, text="Also publish into library folder (updates index.json):",
            variable=self.publish_var,
        ).pack(side="left")
        self.library_var = tk.StringVar(value=str(DEFAULT_LIBRARY))
        ttk.Entry(row, textvariable=self.library_var).pack(side="left", fill="x", expand=True, padx=6)
        ttk.Button(row, text="Browse...", command=self._browse_library).pack(side="left")

        self.generate_button = ttk.Button(self, text="Generate timings", command=self._on_generate)
        self.generate_button.pack(pady=6)
        self.status_var = tk.StringVar(value="Ready.")
        ttk.Label(self, textvariable=self.status_var).pack()

        preview = ttk.LabelFrame(self, text="Calculator preview (what the display will show)")
        preview.pack(fill="x", **pad)
        screen = tk.Frame(preview, bg="#fafafa", relief="sunken", borderwidth=2)
        screen.pack(fill="x", padx=8, pady=6)
        self.preview_label = tk.Label(
            screen, text="Generate timings (or load a JSON) to preview",
            anchor="e", justify="right", wraplength=700,
            bg="#fafafa", fg="#212121", font=("Segoe UI", 20, "bold"), height=2,
        )
        self.preview_label.pack(fill="x", padx=12, pady=10)
        preview_controls = ttk.Frame(preview)
        preview_controls.pack(fill="x", padx=8, pady=2)
        self.preview_play_button = ttk.Button(
            preview_controls, text="Play preview", command=self._toggle_preview_play
        )
        self.preview_play_button.pack(side="left", padx=2)
        self.preview_scale_var = tk.DoubleVar(value=0.0)
        self.preview_scale = tk.Scale(
            preview_controls, from_=0, to=1, resolution=0.1, orient="horizontal",
            variable=self.preview_scale_var, showvalue=False,
            command=lambda _v: self._update_preview(),
        )
        self.preview_scale.pack(side="left", fill="x", expand=True, padx=6)
        self.preview_time_var = tk.StringVar(value="0.0s / 0.0s")
        ttk.Label(preview_controls, textvariable=self.preview_time_var).pack(side="left", padx=4)
        ttk.Button(preview_controls, text="Load JSON...", command=self._load_preview_file).pack(side="left", padx=2)

        log_frame = ttk.LabelFrame(self, text="Log")
        log_frame.pack(fill="both", expand=True, **pad)
        self.log_text = tk.Text(log_frame, height=8, wrap="word", state="disabled")
        self.log_text.pack(fill="both", expand=True, padx=6, pady=6)

        self._log("Ready. Add MP3 files, optionally paste/fetch lyric text, then Generate.")

    # ---------- helpers ----------
    def _log(self, message):
        self.log_text.config(state="normal")
        self.log_text.insert("end", message + "\n")
        self.log_text.see("end")
        self.log_text.config(state="disabled")

    def _poll_queue(self):
        try:
            while True:
                kind, payload = self._queue.get_nowait()
                if kind == "log":
                    self._log(payload)
                elif kind == "preview":
                    self._load_preview(payload)
                elif kind == "fetched":
                    self._set_lyrics_text(payload)
                    self.use_reference_var.set(True)
                    self._log("Lyrics fetched into the box — edit/trim lines, then Generate.")
                elif kind == "done":
                    self._running = False
                    self.generate_button.config(state="normal")
                    self.status_var.set("Done. Scrub the preview to check the display.")
                elif kind == "error":
                    self._running = False
                    self.generate_button.config(state="normal")
                    self.status_var.set("Failed — see log.")
                    self._log(payload)
                    messagebox.showerror("Generation failed", "See the log for details.")
        except queue.Empty:
            pass
        self.after(100, self._poll_queue)

    def _set_lyrics_text(self, text):
        self.lyrics_text.delete("1.0", "end")
        self.lyrics_text.insert("1.0", text)

    # ---------- file picking ----------
    def _add_files(self):
        picked = filedialog.askopenfilenames(
            title="Choose songs",
            initialdir=str(PROJECT_ROOT / "assets" / "songs"),
            filetypes=[("Audio", "*.mp3 *.wav"), ("All files", "*.*")],
        )
        for name in picked:
            path = Path(name)
            if path not in self.files:
                self.files.append(path)
                self.file_list.insert("end", str(path))

    def _add_folder(self):
        folder = filedialog.askdirectory(title="Choose folder of songs")
        if not folder:
            return
        for path in sorted(Path(folder).glob("*.mp3")) + sorted(Path(folder).glob("*.wav")):
            if path not in self.files:
                self.files.append(path)
                self.file_list.insert("end", str(path))

    def _remove_selected(self):
        for index in reversed(self.file_list.curselection()):
            self.file_list.delete(index)
            del self.files[index]

    def _browse_output(self):
        picked = filedialog.askdirectory(title="Output folder")
        if picked:
            self.output_var.set(picked)

    def _browse_library(self):
        picked = filedialog.askdirectory(title="Cloud library folder")
        if picked:
            self.library_var.set(picked)

    # ---------- reference lyrics ----------
    def _load_lyrics_file(self):
        picked = filedialog.askopenfilename(
            title="Lyrics text file",
            filetypes=[("Text", "*.txt *.lrc"), ("All files", "*.*")],
        )
        if not picked:
            return
        text = Path(picked).read_text(encoding="utf-8", errors="replace")
        self._set_lyrics_text(text)
        self.use_reference_var.set(True)
        self._log(f"Loaded lyrics from {picked}")

    def _clear_lyrics(self):
        self.lyrics_text.delete("1.0", "end")

    def _fetch_into_box(self):
        title = self.title_var.get().strip()
        if not title and self.files:
            title = _format_title(self.files[0].stem)
        if not title:
            messagebox.showwarning(
                "Fetch lyrics",
                "Add a song file first, or type a title to search LRCLIB.",
            )
            return
        artist = self.artist_var.get().strip() or None
        self._log(f"Fetching lyrics for '{title}' from LRCLIB...")

        def fetch():
            try:
                text = fetch_plain_lyrics(title, artist)
            except Exception as error:  # defensive; helper already handles errors
                text = None
                self._queue.put(("log", f"Fetch failed: {error}"))
                return
            if text:
                self._queue.put(("fetched", text))
            else:
                self._queue.put(("log", "No lyrics found on LRCLIB for that title/artist."))

        threading.Thread(target=fetch, daemon=True).start()

    # ---------- preview ----------
    def _load_preview(self, fragments):
        self._preview_fragments = fragments or []
        self._preview_duration = _preview_duration(fragments)
        self._stop_preview_playback()
        self.preview_scale.config(to=max(self._preview_duration, 1.0))
        self.preview_scale_var.set(0.0)
        self._update_preview()

    def _load_preview_file(self):
        picked = filedialog.askopenfilename(
            title="Timing JSON to preview",
            initialdir=str(SCRIPT_DIR / "output"),
            filetypes=[("Timing JSON", "*.json"), ("All files", "*.*")],
        )
        if not picked:
            return
        try:
            fragments = json.loads(Path(picked).read_text(encoding="utf-8"))
        except Exception as error:
            messagebox.showerror("Preview", f"Could not read that JSON: {error}")
            return
        if isinstance(fragments, list):
            self._load_preview(fragments)
        else:
            messagebox.showerror("Preview", "That JSON is not a fragment list.")

    def _update_preview(self):
        position = float(self.preview_scale_var.get())
        text, color = preview_frame_at(self._preview_fragments, position)
        self.preview_label.config(
            text=text if text else " ",
            fg=_COLOR_HEX.get(color, "#212121"),
        )
        self.preview_time_var.set(
            f"{position:.1f}s / {self._preview_duration:.1f}s"
        )

    def _toggle_preview_play(self):
        if self._preview_playing:
            self._stop_preview_playback()
            return
        if not self._preview_fragments:
            messagebox.showwarning(
                "Preview", "Generate timings first, or load a JSON to preview."
            )
            return
        if float(self.preview_scale_var.get()) >= self._preview_duration:
            self.preview_scale_var.set(0.0)
        self._preview_playing = True
        self.preview_play_button.config(text="Pause preview")
        self._preview_tick()

    def _stop_preview_playback(self):
        self._preview_playing = False
        if self._preview_after is not None:
            try:
                self.after_cancel(self._preview_after)
            except Exception:
                pass
            self._preview_after = None
        self.preview_play_button.config(text="Play preview")

    def _preview_tick(self):
        if not self._preview_playing:
            return
        position = float(self.preview_scale_var.get()) + 0.05
        if position >= self._preview_duration:
            self.preview_scale_var.set(self._preview_duration)
            self._update_preview()
            self._stop_preview_playback()
            return
        self.preview_scale_var.set(position)
        self._update_preview()
        self._preview_after = self.after(50, self._preview_tick)

    # ---------- generation ----------
    def _on_generate(self):
        if self._running:
            return
        if not self.files:
            messagebox.showwarning("No songs", "Add at least one MP3 first.")
            return
        output_dir = self.output_var.get().strip()
        if not output_dir:
            messagebox.showwarning("No output folder", "Choose an output folder.")
            return
        if self.publish_var.get() and not self.library_var.get().strip():
            messagebox.showwarning("No library folder", "Choose the cloud library folder to publish into.")
            return

        reference_text = self.lyrics_text.get("1.0", "end-1c")
        use_reference = (
            self.use_reference_var.get() and bool(reference_text.strip())
        )
        opts = {
            "model": self.model_var.get(),
            "device": self.device_var.get(),
            "language": self.language_var.get().strip() or None,
            "use_reference": use_reference,
            "reference_text": reference_text if use_reference else None,
            "title": self.title_var.get().strip(),
            "output_dir": output_dir,
            "publish": self.publish_var.get(),
            "library_dir": self.library_var.get().strip(),
        }
        self._running = True
        self.generate_button.config(state="disabled")
        self.status_var.set("Generating... (first run downloads the model)")
        self._log(f"Generating for {len(self.files)} file(s)...")
        thread = threading.Thread(
            target=self._worker, args=(list(self.files), opts), daemon=True
        )
        thread.start()

    def _worker(self, files, opts):
        def log(message):
            self._queue.put(("log", message))

        try:
            compute = "float16" if opts["device"] == "cuda" else "int8"
            log(f"Loading model '{opts['model']}' on {opts['device']} ({compute})...")
            model = _load_model(opts["model"], opts["device"], compute)
            timing_args = types.SimpleNamespace(
                min_newline_gap=0.8, char_delay_min=0.03, char_delay_max=0.15
            )
            output_dir = Path(opts["output_dir"])
            output_dir.mkdir(parents=True, exist_ok=True)

            for audio_path in files:
                log(f"Transcribing {audio_path.name} ...")
                words, info = _transcribe_words(
                    model, audio_path, opts["language"], vad=False
                )
                if not words:
                    log(f"  ! No words detected in {audio_path.name}; skipping.")
                    continue

                title = _format_title(audio_path.stem)
                if len(files) == 1 and opts["title"]:
                    title = opts["title"]

                if opts["use_reference"]:
                    fragments = align_reference(
                        words, opts["reference_text"], timing_args
                    )
                else:
                    fragments = _words_to_fragments(words, timing_args)

                out_path = output_dir / (audio_path.stem + ".json")
                out_path.write_text(
                    json.dumps(fragments, ensure_ascii=False, indent=2),
                    encoding="utf-8",
                )
                log(
                    f"  -> {out_path} ({len(fragments)} fragments, "
                    f"{info.language} p={info.language_probability:.2f})"
                )
                self._queue.put(("preview", fragments))
                if opts["publish"]:
                    entry = publish_song(
                        Path(opts["library_dir"]), audio_path, fragments, title=title
                    )
                    log(f"  -> published to cloud library as '{entry['title']}'")
            self._queue.put(("done", None))
        except Exception:
            self._queue.put(("error", traceback.format_exc()))


if __name__ == "__main__":
    GeneratorApp().mainloop()
