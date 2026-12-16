#!/usr/bin/env python3
"""Desktop GUI for the Ringo lyrics generator.

Pick MP3(s), choose how the words come from (transcription only, a lyric
text file, or fetched from LRCLIB), hit Generate — timing JSON lands in the
output folder, optionally published straight into the cloud library folder
(whose index.json the app syncs from).

Run via the desktop shortcut / .bat, or:  python gui.py
"""

import json
import queue
import sys
import threading
import types
import traceback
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


class GeneratorApp(tk.Tk):
    def __init__(self):
        super().__init__()
        self.title("Ringo Lyrics Generator")
        self.geometry("780x660")
        self.minsize(680, 560)
        self.files = []
        self._queue = queue.Queue()
        self._running = False
        self._build_ui()
        self.after(100, self._poll_queue)

    # ---------- UI ----------
    def _build_ui(self):
        pad = {"padx": 10, "pady": 4}

        files_frame = ttk.LabelFrame(self, text="Songs (MP3 / WAV)")
        files_frame.pack(fill="x", **pad)
        self.file_list = tk.Listbox(files_frame, height=5)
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

        ref = ttk.LabelFrame(self, text="Lyrics text (optional — fixes wording, timing is aligned to it)")
        ref.pack(fill="x", **pad)
        self.ref_mode = tk.StringVar(value="none")
        ttk.Radiobutton(
            ref, text="Transcription only", variable=self.ref_mode, value="none",
            command=self._sync_ref_fields,
        ).pack(anchor="w", padx=8, pady=2)
        ttk.Radiobutton(
            ref, text="Use lyrics file:", variable=self.ref_mode, value="file",
            command=self._sync_ref_fields,
        ).pack(anchor="w", padx=8, pady=2)
        file_row = ttk.Frame(ref)
        file_row.pack(fill="x", padx=24, pady=2)
        self.lyrics_var = tk.StringVar()
        self.lyrics_entry = ttk.Entry(file_row, textvariable=self.lyrics_var)
        self.lyrics_entry.pack(side="left", fill="x", expand=True)
        self.lyrics_browse = ttk.Button(file_row, text="Browse...", command=self._browse_lyrics)
        self.lyrics_browse.pack(side="left", padx=6)
        ttk.Radiobutton(
            ref, text="Fetch lyrics from LRCLIB (internet):", variable=self.ref_mode,
            value="fetch", command=self._sync_ref_fields,
        ).pack(anchor="w", padx=8, pady=2)
        fetch_row = ttk.Frame(ref)
        fetch_row.pack(fill="x", padx=24, pady=2)
        ttk.Label(fetch_row, text="Title:").pack(side="left")
        self.title_var = tk.StringVar()
        self.title_entry = ttk.Entry(fetch_row, textvariable=self.title_var, width=24)
        self.title_entry.pack(side="left", padx=4)
        ttk.Label(fetch_row, text="Artist:").pack(side="left", padx=(8, 0))
        self.artist_var = tk.StringVar()
        self.artist_entry = ttk.Entry(fetch_row, textvariable=self.artist_var, width=18)
        self.artist_entry.pack(side="left", padx=4)
        ttk.Label(fetch_row, text="(blank = from filename)").pack(side="left")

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
        self.generate_button.pack(pady=8)
        self.status_var = tk.StringVar(value="Ready.")
        ttk.Label(self, textvariable=self.status_var).pack()

        log_frame = ttk.LabelFrame(self, text="Log")
        log_frame.pack(fill="both", expand=True, **pad)
        self.log_text = tk.Text(log_frame, height=10, wrap="word", state="disabled")
        self.log_text.pack(fill="both", expand=True, padx=6, pady=6)

        self._sync_ref_fields()
        self._log("Ready. Add MP3 files, then press Generate timings.")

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
                elif kind == "done":
                    self._running = False
                    self.generate_button.config(state="normal")
                    self.status_var.set("Done.")
                elif kind == "error":
                    self._running = False
                    self.generate_button.config(state="normal")
                    self.status_var.set("Failed — see log.")
                    self._log(payload)
                    messagebox.showerror("Generation failed", "See the log for details.")
        except queue.Empty:
            pass
        self.after(100, self._poll_queue)

    def _sync_ref_fields(self):
        mode = self.ref_mode.get()
        state_file = "normal" if mode == "file" else "disabled"
        state_fetch = "normal" if mode == "fetch" else "disabled"
        self.lyrics_entry.config(state=state_file)
        self.lyrics_browse.config(state=state_file)
        self.title_entry.config(state=state_fetch)
        self.artist_entry.config(state=state_fetch)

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

    def _browse_lyrics(self):
        picked = filedialog.askopenfilename(
            title="Lyrics text file",
            filetypes=[("Text", "*.txt *.lrc"), ("All files", "*.*")],
        )
        if picked:
            self.lyrics_var.set(picked)

    def _browse_library(self):
        picked = filedialog.askdirectory(title="Cloud library folder")
        if picked:
            self.library_var.set(picked)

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
        mode = self.ref_mode.get()
        if mode == "file" and not Path(self.lyrics_var.get()).is_file():
            messagebox.showwarning("No lyrics file", "Choose a lyrics text file.")
            return
        if self.publish_var.get() and not self.library_var.get().strip():
            messagebox.showwarning("No library folder", "Choose the cloud library folder to publish into.")
            return

        opts = {
            "model": self.model_var.get(),
            "device": self.device_var.get(),
            "language": self.language_var.get().strip() or None,
            "mode": mode,
            "lyrics_path": self.lyrics_var.get().strip(),
            "title": self.title_var.get().strip(),
            "artist": self.artist_var.get().strip() or None,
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
            reference_from_file = None
            if opts["mode"] == "file":
                reference_from_file = Path(opts["lyrics_path"]).read_text(
                    encoding="utf-8", errors="replace"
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

                reference_text = reference_from_file
                title = _format_title(audio_path.stem)
                if opts["mode"] == "fetch":
                    if len(files) == 1 and opts["title"]:
                        title = opts["title"]
                    log(f"  Fetching lyrics for '{title}' from LRCLIB...")
                    reference_text = fetch_plain_lyrics(title, opts["artist"])
                    if not reference_text:
                        log("  ! No lyrics found; using transcription only.")

                if reference_text:
                    fragments = align_reference(words, reference_text, timing_args)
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
