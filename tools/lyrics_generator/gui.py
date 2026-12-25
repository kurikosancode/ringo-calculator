#!/usr/bin/env python3
"""Desktop GUI for the Ringo lyrics generator.

Left pane: pick MP3(s), optionally paste/load/fetch lyric text (editable —
delete lines that aren't in your clip), generate timing JSON, optionally
publish into the cloud library folder.

Right pane: calculator preview (plays the song with the display typing in
sync; scrub or pause like a media player) and a fragment editor — select
any generated fragment to change its text, start time, per-character
delay, new-line flag or color, then Save JSON.

Run via the desktop shortcut / .bat, or:  python gui.py
"""

import json
import queue
import shutil
import subprocess
import sys
import threading
import time
import traceback
import types
from pathlib import Path

import tkinter as tk
from tkinter import filedialog, messagebox, ttk

import numpy as np

SCRIPT_DIR = Path(__file__).resolve().parent
PROJECT_ROOT = SCRIPT_DIR.parents[1]
sys.path.insert(0, str(SCRIPT_DIR))

from generate_timings import (  # noqa: E402
    _format_title,
    _load_model,
    _smooth_delays,
    _transcribe_words,
    _words_to_fragments,
    align_reference,
    fetch_plain_lyrics,
    publish_song,
)

DEFAULT_LIBRARY = PROJECT_ROOT.parent / "ringo-calculator-library"
PREFS_PATH = SCRIPT_DIR / "gui_prefs.json"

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

_COLOR_CHOICES = list(_COLOR_HEX.keys())

_UI_FONT = "Segoe UI" if sys.platform.startswith("win") else "DejaVu Sans"
_MONO_FONT = "Consolas" if sys.platform.startswith("win") else "DejaVu Sans Mono"

# Modern, calm palette: light grey canvas, white inputs, amber accent
# (matches the orange "=" app icon).
_BG = "#f2f4f7"
_PANEL = "#ffffff"
_TEXT = "#1f2937"
_MUTED = "#667085"
_BORDER = "#d5dbe3"
_ACCENT = "#d97706"
_ACCENT_HOVER = "#b45309"
_ACCENT_SOFT = "#fdeeda"
_LOG_BG = "#17202b"
_LOG_FG = "#e6edf3"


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
    text = "".join(frag.get("lyric", "") for frag in fragments[start:index])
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


def _find_node():
    """Locate a Node.js binary for yt-dlp's YouTube JS deciphering.

    Checks PATH first, then common user-local install spots (desktop
    sessions often launch without ~/.local/bin on PATH). Returns the
    absolute path, or None when Node is not installed.
    """
    found = shutil.which("node")
    if found:
        return found
    for candidate in (
        Path.home() / ".local" / "bin" / "node",
        Path("/usr/local/bin/node"),
        Path("/opt/homebrew/bin/node"),
    ):
        if candidate.is_file() and candidate.stat().st_mode & 0o111:
            return str(candidate)
    return None


def _git_publish_library(library_dir, message):
    """Commit and push a cloud library repo after publishing into it.

    Returns ("pushed", branch) or ("clean", "") when there is nothing to
    commit. Raises RuntimeError with git's output tail on failure.
    """
    library_dir = str(library_dir)

    def run(*args):
        return subprocess.run(
            ["git", "-C", library_dir, *args],
            capture_output=True,
            text=True,
            timeout=180,
        )

    def fail(prefix, result):
        detail = (result.stderr or result.stdout or "").strip()[-300:]
        raise RuntimeError(f"{prefix}: {detail}")

    inside = run("rev-parse", "--is-inside-work-tree")
    if inside.returncode != 0 or inside.stdout.strip() != "true":
        raise RuntimeError(
            f"{library_dir} is not a git repository "
            "(clone the library repo there first)."
        )
    added = run("add", "-A")
    if added.returncode != 0:
        fail("git add failed", added)
    if not run("status", "--porcelain").stdout.strip():
        return "clean", ""
    committed = run("commit", "-m", message)
    if committed.returncode != 0:
        fail("git commit failed", committed)
    branch = run("rev-parse", "--abbrev-ref", "HEAD").stdout.strip() or "main"
    pushed = run("push", "origin", branch)
    if pushed.returncode != 0:
        fail("git push failed", pushed)
    return "pushed", branch


def _decode_waveform_samples(audio_path):
    """Decode a short-ish audio file to mono 8 kHz int16 samples for the
    trim waveform strip (via ffmpeg, already required by the GUI)."""
    try:
        result = subprocess.run(
            [
                "ffmpeg", "-v", "error", "-i", str(audio_path),
                "-ac", "1", "-ar", "8000", "-f", "s16le", "-",
            ],
            capture_output=True,
            timeout=180,
        )
    except Exception:
        return np.empty(0, dtype=np.int16)
    if result.returncode != 0 or not result.stdout:
        return np.empty(0, dtype=np.int16)
    return np.frombuffer(result.stdout, dtype="<i2").copy()


def _search_targets(yt_dlp, opts, query):
    """Resolve a download query to concrete video URLs to try, in order.

    URLs pass through unchanged. Searches are resolved with the default
    client (extract_flat) into up to 3 result watch URLs; applying a
    player_client to the search itself can surface a different result
    whose media URLs are blocked. Falls back to a ytsearch1: target when
    the flat search fails.
    """
    if query.startswith("http"):
        return [query]
    try:
        search_opts = {
            **opts,
            "extract_flat": True,
            "skip_download": True,
            "noplaylist": False,
        }
        with yt_dlp.YoutubeDL(search_opts) as ydl:
            info = ydl.extract_info(f"ytsearch5:{query}", download=False)
    except Exception:
        return [f"ytsearch1:{query}"]
    targets = []
    for entry in info.get("entries") or []:
        url = entry.get("url") or ""
        if url.startswith("http"):
            targets.append(url)
        elif entry.get("id"):
            targets.append(f"https://www.youtube.com/watch?v={entry['id']}")
    return targets[:3] or [f"ytsearch1:{query}"]


def scale_char_delays(fragments, speed):
    """Scale every fragment's charDelay by 1/`speed` in place.

    `speed` > 1 types faster (shorter delays), < 1 slower. Results are
    clamped to 0.005-1.0s per character. Returns the number of fragments
    scaled. Raises ValueError for a non-positive speed.
    """
    if speed <= 0:
        raise ValueError("char speed must be positive")
    for frag in fragments:
        delay = float(frag.get("charDelay", 0.07) or 0.07) / speed
        frag["charDelay"] = round(min(max(delay, 0.005), 1.0), 4)
    return len(fragments)


class GeneratorApp(tk.Tk):
    def __init__(self):
        super().__init__()
        self.title("Ringo Lyrics Generator")
        self._prefs = self._read_prefs_file()
        # Fit the actual screen: a fixed 1180x820 window overflows smaller
        # (e.g. 768p) displays and cuts off the bottom controls. A saved
        # window size from last session wins when it still fits.
        screen_w = self.winfo_screenwidth()
        screen_h = self.winfo_screenheight()
        saved_w, saved_h = self._prefs.get("width"), self._prefs.get("height")
        width = (
            saved_w
            if isinstance(saved_w, int) and 900 <= saved_w <= screen_w - 40
            else min(1180, max(900, screen_w - 40))
        )
        height = (
            saved_h
            if isinstance(saved_h, int) and 640 <= saved_h <= screen_h - 90
            else min(900, max(640, screen_h - 90))
        )
        self.geometry(f"{width}x{height}")
        self.minsize(min(900, width), min(680, height))
        self.files = []
        self._queue = queue.Queue()
        self._running = False
        self._preview_fragments = []
        self._preview_duration = 0.0
        self._preview_playing = False
        self._preview_after = None
        self._pygame = None
        self._preview_audio_path = None
        self._preview_audio_loaded = None
        self._preview_audio_paused = False
        self._preview_audio_playing = False
        self._preview_scrubbing = False
        self._preview_needs_seek = False
        self._trim_playing = False
        self._trim_scrubbing = False
        self._trim_audio_loaded = None
        self._trim_audio_paused = False
        self._trim_audio_playing = False
        self._trim_needs_seek = False
        self._trim_start_offset = 0.0
        self._trim_started_at = 0.0
        self._trim_after = None
        self._trim_duration = 0.0
        self._duration_cache = {}
        self._edit_fragments = []
        self._edit_source_path = None
        self._edit_index = None
        self._playing_row = None
        self._pending_duplicate_anchor = None
        self._loaded_field_values = None
        self._field_selection = ()
        self._drag_anchor = None
        self._drag_moved = False
        self._drag_add_mode = False
        self._drag_snapshot = ()
        self._undo_stack = []
        self._in_editor_select = False
        self._waveform_cache = {}
        self._waveform_samples = np.empty(0, dtype=np.int16)
        self._waveform_path = None
        self._waveform_played_x = -1
        self.dblclick_play_var = tk.BooleanVar(value=False)
        self._setup_styles()
        self._build_ui()
        self._apply_saved_prefs()
        # Scroll with the mouse wheel anywhere (Linux/X11 reports wheel
        # motion as Button-4/5, not <MouseWheel> — those bindings are what
        # make wheel scrolling work outside Windows).
        self.bind_all("<Button-4>", self._on_wheel_any)
        self.bind_all("<Button-5>", self._on_wheel_any)
        self.bind_all("<MouseWheel>", self._on_wheel_any)
        # Keyboard shortcuts (guarded against text-entry focus in handlers).
        self.bind_all("<space>", self._on_space_shortcut)
        self.bind_all("<Control-d>", self._on_ctrl_d_shortcut)
        self.bind_all("<Control-z>", self._on_undo_shortcut)
        self.bind_all("<Delete>", self._on_delete_shortcut)
        self.bind_all("<Up>", lambda e: self._on_arrow_shortcut(e, -1))
        self.bind_all("<Down>", lambda e: self._on_arrow_shortcut(e, 1))
        self.protocol("WM_DELETE_WINDOW", self._on_close)
        self.after(100, self._poll_queue)

    # ---------- styles ----------
    def _setup_styles(self):
        self.configure(bg=_BG)
        style = ttk.Style(self)
        for theme in ("clam", "default"):
            try:
                style.theme_use(theme)
                break
            except Exception:
                continue
        style.configure(
            ".", background=_BG, foreground=_TEXT, font=(_UI_FONT, 10)
        )
        style.configure("TFrame", background=_BG)
        style.configure("TLabel", background=_BG, foreground=_TEXT)
        style.configure(
            "Section.TLabelframe",
            background=_BG,
            bordercolor=_BORDER,
            relief="solid",
            borderwidth=1,
        )
        style.configure(
            "Section.TLabelframe.Label",
            background=_BG,
            foreground=_TEXT,
            font=(_UI_FONT, 10, "bold"),
        )
        style.configure(
            "Title.TLabel", font=(_UI_FONT, 18, "bold"), foreground=_TEXT
        )
        style.configure("Hint.TLabel", foreground=_MUTED, font=(_UI_FONT, 9))
        style.configure(
            "TButton",
            font=(_UI_FONT, 10),
            padding=(10, 5),
            background=_PANEL,
            foreground=_TEXT,
            bordercolor=_BORDER,
            relief="flat",
        )
        style.map(
            "TButton",
            background=[("active", "#e8edf3"), ("disabled", "#eef1f5")],
            foreground=[("active", _TEXT), ("disabled", "#98a2b3")],
            bordercolor=[("active", _BORDER), ("disabled", _BORDER)],
        )
        style.configure(
            "Accent.TButton",
            font=(_UI_FONT, 11, "bold"),
            padding=(16, 8),
            background=_ACCENT,
            foreground="#ffffff",
            bordercolor=_ACCENT,
            relief="flat",
        )
        style.configure(
            "CompactAccent.TButton",
            font=(_UI_FONT, 10, "bold"),
            padding=(10, 5),
            background=_ACCENT,
            foreground="#ffffff",
            bordercolor=_ACCENT,
            relief="flat",
        )
        style.map(
            "Accent.TButton",
            background=[("active", _ACCENT_HOVER), ("disabled", "#d0d5dd")],
            foreground=[("active", "#ffffff"), ("disabled", "#ffffff")],
            bordercolor=[("active", _ACCENT_HOVER), ("disabled", "#d0d5dd")],
        )
        style.map(
            "CompactAccent.TButton",
            background=[("active", _ACCENT_HOVER), ("disabled", "#d0d5dd")],
            foreground=[("active", "#ffffff"), ("disabled", "#ffffff")],
            bordercolor=[("active", _ACCENT_HOVER), ("disabled", "#d0d5dd")],
        )
        style.configure(
            "TEntry",
            padding=(6, 4),
            fieldbackground=_PANEL,
            foreground=_TEXT,
            bordercolor=_BORDER,
        )
        style.configure(
            "TCombobox",
            padding=(6, 3),
            fieldbackground=_PANEL,
            foreground=_TEXT,
            bordercolor=_BORDER,
        )
        style.configure("TCheckbutton", background=_BG, foreground=_TEXT)
        style.map(
            "TCheckbutton",
            background=[("active", _BG)],
            foreground=[("active", _TEXT)],
        )
        style.configure(
            "Treeview",
            background=_PANEL,
            fieldbackground=_PANEL,
            foreground=_TEXT,
            rowheight=24,
            font=(_UI_FONT, 9),
            bordercolor=_BORDER,
            relief="flat",
        )
        style.configure(
            "Treeview.Heading",
            background="#eaeef3",
            foreground=_TEXT,
            font=(_UI_FONT, 9, "bold"),
            relief="flat",
            padding=(6, 4),
            bordercolor=_BORDER,
        )
        style.map(
            "Treeview",
            background=[("selected", _ACCENT_SOFT)],
            foreground=[("selected", _TEXT)],
        )
        style.configure(
            "TScrollbar",
            background=_PANEL,
            troughcolor=_BG,
            bordercolor=_BORDER,
            arrowcolor=_MUTED,
        )

    # ---------- UI ----------
    def _build_ui(self):
        root = ttk.Frame(self, padding=14)
        root.pack(fill="both", expand=True)

        header = ttk.Frame(root)
        header.pack(fill="x", pady=(0, 10))
        try:
            logo_path = PROJECT_ROOT / "assets" / "images" / "logo.png"
            self._logo_image = tk.PhotoImage(file=str(logo_path))
            factor = max(1, self._logo_image.width() // 52)
            if factor > 1:
                self._logo_image = self._logo_image.subsample(factor, factor)
            ttk.Label(header, image=self._logo_image).pack(side="left", padx=(0, 8))
            self.iconphoto(True, self._logo_image)
        except Exception:
            self._logo_image = None
        ttk.Label(header, text="Ringo Lyrics Generator", style="Title.TLabel").pack(side="left")
        self.status_var = tk.StringVar(value="Ready")
        ttk.Label(header, textvariable=self.status_var, style="Hint.TLabel").pack(side="right")

        # Log is a fixed-height bar docked at the bottom of the window so it
        # can never be squeezed off-screen by the expanding panes above it.
        log_frame = ttk.LabelFrame(root, text="Log", style="Section.TLabelframe")
        log_frame.pack(side="bottom", fill="x", pady=(6, 0))
        self.log_text = tk.Text(
            log_frame,
            height=5,
            wrap="word",
            state="disabled",
            bg=_LOG_BG,
            fg=_LOG_FG,
            insertbackground=_LOG_FG,
            selectbackground=_ACCENT,
            selectforeground="#ffffff",
            relief="flat",
            highlightthickness=1,
            highlightcolor=_BORDER,
            highlightbackground=_BORDER,
            font=(_MONO_FONT, 9),
            padx=8,
            pady=6,
        )
        self.log_text.pack(fill="x", padx=8, pady=6)

        paned = ttk.PanedWindow(root, orient="horizontal")
        paned.pack(fill="both", expand=True)
        self._paned = paned
        # Place the sash once mapped (see _place_left_sash): without this
        # the left pane collapses to a sliver and its controls are cut off.
        self.after(80, self._place_left_sash)
        self.after(400, self._place_left_sash)

        # --- Left pane: scrollable column with all controls ---
        left_holder = tk.Frame(paned, highlightthickness=0, bg=_BG)
        paned.add(left_holder, weight=3)
        canvas = tk.Canvas(
            left_holder, highlightthickness=0, borderwidth=0, bg=_BG, width=520
        )
        scrollbar = ttk.Scrollbar(left_holder, orient="vertical", command=canvas.yview)
        canvas.configure(yscrollcommand=scrollbar.set)
        canvas.pack(side="left", fill="both", expand=True)
        scrollbar.pack(side="right", fill="y")
        left = ttk.Frame(canvas, padding=(0, 0, 8, 0))
        window_id = canvas.create_window((0, 0), window=left, anchor="nw")
        left.bind("<Configure>", lambda _e: canvas.configure(scrollregion=canvas.bbox("all")))
        canvas.bind("<Configure>", lambda e: canvas.itemconfig(window_id, width=e.width))
        self._left_canvas = canvas

        def section(parent, title):
            frame = ttk.LabelFrame(parent, text=title, style="Section.TLabelframe")
            frame.pack(fill="x", pady=6)
            return frame

        def path_row(parent, var, command):
            row = ttk.Frame(parent)
            row.pack(fill="x", padx=8, pady=4)
            ttk.Entry(row, textvariable=var).pack(side="left", fill="x", expand=True)
            ttk.Button(row, text="Browse...", command=command).pack(side="left", padx=(6, 0))
            return row

        files_frame = section(left, "Songs (MP3 / WAV)")
        body = ttk.Frame(files_frame)
        body.pack(fill="x", padx=8, pady=4)
        self.file_list = tk.Listbox(
            body,
            height=4,
            exportselection=False,
            bg=_PANEL,
            fg=_TEXT,
            selectbackground=_ACCENT_SOFT,
            selectforeground=_TEXT,
            relief="flat",
            highlightthickness=1,
            highlightcolor=_BORDER,
            highlightbackground=_BORDER,
            font=(_UI_FONT, 10),
            activestyle="none",
        )
        self.file_list.pack(side="left", fill="x", expand=True)
        self.file_list.bind("<<ListboxSelect>>", lambda _e: self._on_song_selected())
        buttons = ttk.Frame(body)
        buttons.pack(side="left", padx=(8, 0))
        ttk.Button(buttons, text="Add files...", command=self._add_files, width=14).pack(fill="x", pady=2)
        ttk.Button(buttons, text="Add folder...", command=self._add_folder, width=14).pack(fill="x", pady=2)
        ttk.Button(buttons, text="Remove selected", command=self._remove_selected, width=14).pack(fill="x", pady=2)
        ttk.Button(buttons, text="From library...", command=self._open_from_library, width=14).pack(fill="x", pady=2)

        ttk.Label(files_frame, text="Output folder for timing JSON:").pack(anchor="w", padx=8, pady=(4, 0))
        self.output_var = tk.StringVar(value=str(SCRIPT_DIR / "output"))
        path_row(files_frame, self.output_var, self._browse_output)

        trim_row = ttk.Frame(files_frame)
        trim_row.pack(fill="x", padx=8, pady=(0, 6))
        ttk.Label(trim_row, text="Trim selected:").pack(side="left", padx=(0, 4))
        self.trim_start_var = tk.StringVar(value="0")
        ttk.Entry(trim_row, textvariable=self.trim_start_var, width=7).pack(side="left", padx=2)
        ttk.Label(trim_row, text="to").pack(side="left", padx=2)
        self.trim_end_var = tk.StringVar()
        ttk.Entry(trim_row, textvariable=self.trim_end_var, width=7).pack(side="left", padx=2)
        ttk.Button(trim_row, text="Trim (sec)", command=self._trim_selected).pack(side="left", padx=6)

        player_row = ttk.Frame(files_frame)
        player_row.pack(fill="x", padx=8, pady=(0, 6))
        self.trim_play_button = ttk.Button(
            player_row, text="Play selected", command=self._toggle_trim_play
        )
        self.trim_play_button.pack(side="left", padx=(0, 4))
        self.trim_scale_var = tk.DoubleVar(value=0.0)
        self.trim_scale = tk.Scale(
            player_row, from_=0, to=1, resolution=0.1, orient="horizontal",
            variable=self.trim_scale_var, showvalue=False,
            command=lambda _v: self._update_trim_time(),
            bg=_BG, fg=_TEXT, troughcolor=_BORDER,
            activebackground=_ACCENT, highlightthickness=0, relief="flat",
        )
        self.trim_scale.pack(side="left", fill="x", expand=True, padx=6)
        self.trim_scale.bind("<ButtonPress-1>", lambda _e: self._on_trim_scrub_start())
        self.trim_scale.bind("<ButtonRelease-1>", lambda _e: self._on_trim_scrub_end())
        self.trim_time_var = tk.StringVar(value="0.0s / 0.0s")
        ttk.Label(player_row, textvariable=self.trim_time_var).pack(side="left", padx=4)

        # Capture buttons get their own row: the player row (Play + slider
        # + time + both buttons) overflowed the pane at narrow widths.
        capture_row = ttk.Frame(files_frame)
        capture_row.pack(fill="x", padx=8, pady=(0, 6))
        ttk.Label(capture_row, text="Capture trim point at playhead:").pack(side="left", padx=(0, 4))
        self.trim_set_start_button = ttk.Button(
            capture_row, text="Set start", command=lambda: self._capture_trim_point(start=True)
        )
        self.trim_set_start_button.pack(side="left", padx=2)
        self.trim_set_end_button = ttk.Button(
            capture_row, text="Set end", command=lambda: self._capture_trim_point(start=False)
        )
        self.trim_set_end_button.pack(side="left", padx=2)
        ttk.Label(
            capture_row, text="(blank end = to end)", style="Hint.TLabel"
        ).pack(side="left", padx=(4, 0))

        # Waveform strip for the selected song (click to seek the trim
        # playhead; the played portion is highlighted while playing).
        self.waveform_canvas = tk.Canvas(
            files_frame,
            height=54,
            bg=_PANEL,
            highlightthickness=1,
            highlightcolor=_BORDER,
            highlightbackground=_BORDER,
            cursor="hand2",
        )
        self.waveform_canvas.pack(fill="x", padx=8, pady=(0, 6))
        self.waveform_canvas.bind("<Configure>", lambda _e: self._draw_waveform())
        self.waveform_canvas.bind("<Button-1>", self._on_waveform_click)

        fetch_frame = section(left, "Fetch a song online (YouTube via yt-dlp)")
        fetch_row = ttk.Frame(fetch_frame)
        fetch_row.pack(fill="x", padx=8, pady=(6, 2))
        ttk.Label(fetch_row, text="Search / URL:").pack(side="left", padx=(0, 4))
        self.fetch_query_var = tk.StringVar()
        ttk.Entry(fetch_row, textvariable=self.fetch_query_var).pack(side="left", fill="x", expand=True, padx=2)
        self.download_button = ttk.Button(
            fetch_row, text="Download", command=self._download_online
        )
        self.download_button.pack(side="left", padx=(6, 0))
        ttk.Label(fetch_frame, text="Save downloads to:").pack(anchor="w", padx=8, pady=(2, 0))
        self.download_dir_var = tk.StringVar(
            value=str(DEFAULT_LIBRARY / "songs")
            if (DEFAULT_LIBRARY / "songs").is_dir()
            else str(PROJECT_ROOT / "assets" / "songs")
        )
        path_row(fetch_frame, self.download_dir_var, self._browse_download_dir)
        ttk.Label(
            fetch_frame,
            text="Downloads the first result as MP3 and adds it to the song list above.",
            style="Hint.TLabel",
        ).pack(anchor="w", padx=8, pady=(0, 6))

        opts = section(left, "Transcription")
        grid = ttk.Frame(opts)
        grid.pack(fill="x", padx=8, pady=6)
        ttk.Label(grid, text="Model").grid(row=0, column=0, sticky="w", padx=(0, 6))
        self.model_var = tk.StringVar(value="small")
        ttk.Combobox(
            grid, textvariable=self.model_var, state="readonly", width=12,
            values=["tiny", "base", "small", "medium", "large-v3"],
        ).grid(row=0, column=1, sticky="w", padx=(0, 18))
        ttk.Label(grid, text="Language").grid(row=0, column=2, sticky="w", padx=(0, 6))
        self.language_var = tk.StringVar()
        ttk.Entry(grid, textvariable=self.language_var, width=14).grid(row=0, column=3, sticky="w", padx=(0, 6))
        ttk.Label(grid, text="(blank = auto)", style="Hint.TLabel").grid(row=0, column=4, sticky="w")
        ttk.Label(grid, text="Device").grid(row=1, column=0, sticky="w", padx=(0, 6), pady=(6, 0))
        self.device_var = tk.StringVar(value="cpu")
        ttk.Combobox(
            grid, textvariable=self.device_var, state="readonly", width=12,
            values=["cpu", "cuda"],
        ).grid(row=1, column=1, sticky="w", padx=(0, 18), pady=(6, 0))
        ttk.Label(grid, text="Lead-in (s)").grid(row=2, column=0, sticky="w", padx=(0, 6), pady=(6, 0))
        self.lead_in_var = tk.StringVar(value="0.08")
        ttk.Entry(grid, textvariable=self.lead_in_var, width=12).grid(
            row=2, column=1, sticky="w", padx=(0, 18), pady=(6, 0)
        )
        ttk.Label(
            grid, text="(words appear earlier; Whisper lands on the vowel)",
            style="Hint.TLabel",
        ).grid(row=2, column=2, columnspan=3, sticky="w", pady=(6, 0))

        ref = section(left, "Lyrics text (optional reference)")
        self.use_reference_var = tk.BooleanVar(value=False)
        ttk.Checkbutton(
            ref,
            text="Use the text below as reference",
            variable=self.use_reference_var,
        ).pack(anchor="w", padx=8, pady=(6, 2))
        self.lyrics_text = tk.Text(
            ref,
            height=6,
            wrap="word",
            font=(_MONO_FONT, 10),
            bg=_PANEL,
            fg=_TEXT,
            insertbackground=_TEXT,
            selectbackground=_ACCENT_SOFT,
            relief="flat",
            highlightthickness=1,
            highlightcolor=_BORDER,
            highlightbackground=_BORDER,
            padx=6,
            pady=4,
        )
        self.lyrics_text.pack(fill="x", padx=8, pady=2)
        ref_buttons = ttk.Frame(ref)
        ref_buttons.pack(fill="x", padx=8, pady=(2, 2))
        ttk.Button(ref_buttons, text="Load .txt...", command=self._load_lyrics_file).pack(side="left", padx=(0, 6))
        ttk.Button(ref_buttons, text="Clear", command=self._clear_lyrics).pack(side="left", padx=2)
        # LRCLIB fetch gets its own row: it overflowed the pane (and cut
        # off the Fetch button) when sharing the Load/Clear row.
        ref_fetch_row = ttk.Frame(ref)
        ref_fetch_row.pack(fill="x", padx=8, pady=(2, 6))
        ttk.Label(ref_fetch_row, text="Fetch from LRCLIB — Title:").pack(side="left", padx=(0, 4))
        self.title_var = tk.StringVar()
        ttk.Entry(ref_fetch_row, textvariable=self.title_var, width=18).pack(
            side="left", fill="x", expand=True, padx=2
        )
        ttk.Label(ref_fetch_row, text="Artist:").pack(side="left", padx=(8, 4))
        self.artist_var = tk.StringVar()
        ttk.Entry(ref_fetch_row, textvariable=self.artist_var, width=12).pack(side="left", padx=2)
        self.fetch_lyrics_button = ttk.Button(
            ref_fetch_row, text="Fetch", command=self._fetch_into_box
        )
        self.fetch_lyrics_button.pack(side="left", padx=6)
        ttk.Label(
            ref,
            text="Tip: after fetching, delete lines that aren't in your MP3 clip before generating.",
            style="Hint.TLabel",
        ).pack(anchor="w", padx=8, pady=(0, 6))

        pub = section(left, "Cloud library")
        self.publish_var = tk.BooleanVar(value=False)
        row = ttk.Frame(pub)
        row.pack(fill="x", padx=8, pady=4)
        ttk.Checkbutton(
            row,
            text="Publish into library folder (updates index.json):",
            variable=self.publish_var,
        ).pack(side="left")
        self.library_var = tk.StringVar(value=str(DEFAULT_LIBRARY))
        ttk.Entry(row, textvariable=self.library_var).pack(side="left", fill="x", expand=True, padx=6)
        ttk.Button(row, text="Browse...", command=self._browse_library).pack(side="left")

        self.generate_button = ttk.Button(
            left, text="Generate timings", style="Accent.TButton", command=self._on_generate
        )
        self.generate_button.pack(fill="x", pady=(10, 2))

        # --- Right pane: preview, editor, log ---
        right = ttk.Frame(paned, padding=(10, 0, 0, 0))
        paned.add(right, weight=2)

        preview = section(right, "Calculator preview")
        screen = tk.Frame(
            preview,
            bg=_PANEL,
            relief="solid",
            borderwidth=1,
            highlightthickness=1,
            highlightcolor=_BORDER,
            highlightbackground=_BORDER,
        )
        screen.pack(fill="x", padx=8, pady=(6, 2))
        self.preview_label = tk.Label(
            screen, text="Generate timings (or load a JSON) to preview",
            anchor="e", justify="right", wraplength=340,
            bg=_PANEL, fg=_TEXT, font=(_UI_FONT, 18, "bold"), height=2,
        )
        self.preview_label.pack(fill="x", padx=10, pady=8)
        self.preview_label.config(cursor="hand2")
        self.preview_label.bind("<Button-1>", self._select_fragment_at_preview)
        # Keep wrapping matched to the actual display width so text is
        # not clipped when the window/pane is narrow.
        screen.bind(
            "<Configure>",
            lambda e: self.preview_label.config(
                wraplength=max(120, e.width - 24)
            ),
        )
        controls = ttk.Frame(preview)
        controls.pack(fill="x", padx=8, pady=(0, 6))
        self.preview_play_button = ttk.Button(
            controls, text="Play", command=self._toggle_preview_play
        )
        self.preview_play_button.pack(side="left", padx=(0, 4))
        self.preview_scale_var = tk.DoubleVar(value=0.0)
        self.preview_scale = tk.Scale(
            controls, from_=0, to=1, resolution=0.1, orient="horizontal",
            variable=self.preview_scale_var, showvalue=False,
            command=lambda _v: self._update_preview(),
            bg=_BG, fg=_TEXT, troughcolor=_BORDER,
            activebackground=_ACCENT, highlightthickness=0, relief="flat",
        )
        self.preview_scale.pack(side="left", fill="x", expand=True, padx=6)
        self.preview_scale.bind("<ButtonPress-1>", lambda _e: self._on_scrub_start())
        self.preview_scale.bind("<ButtonRelease-1>", lambda _e: self._on_scrub_end())
        self.preview_time_var = tk.StringVar(value="0.0s / 0.0s")
        ttk.Label(controls, textvariable=self.preview_time_var).pack(side="left", padx=4)
        ttk.Button(controls, text="Load JSON...", command=self._load_preview_file).pack(side="left", padx=(4, 0))
        preview_opts = ttk.Frame(preview)
        preview_opts.pack(fill="x", padx=8, pady=(0, 6))
        ttk.Checkbutton(
            preview_opts,
            text="Play on double-click in editor (off = seek only)",
            variable=self.dblclick_play_var,
        ).pack(side="left")

        editor = section(right, "Timing editor")
        editor.pack(fill="both", expand=True)
        tree_frame = ttk.Frame(editor)
        self.editor_tree = ttk.Treeview(
            tree_frame,
            columns=("num", "lyric", "start", "delay", "newline", "color"),
            show="headings", selectmode="extended", height=10,
        )
        headings = {
            "num": ("#", 28, 24),
            "lyric": ("Lyric", 120, 70),
            "start": ("Start (s)", 72, 40),
            "delay": ("Char delay", 92, 44),
            "newline": ("New line", 74, 40),
            "color": ("Color", 60, 38),
        }
        for column, (title, width, minwidth) in headings.items():
            self.editor_tree.heading(column, text=title)
            self.editor_tree.column(
                column, width=width, minwidth=minwidth,
                anchor="center" if column != "lyric" else "w",
                stretch=(column == "lyric"),
            )
        tree_scroll = ttk.Scrollbar(tree_frame, orient="vertical", command=self.editor_tree.yview)
        self.editor_tree.configure(yscrollcommand=tree_scroll.set)
        self.editor_tree.pack(side="left", fill="both", expand=True)
        tree_scroll.pack(side="right", fill="y")
        self.editor_tree.bind("<<TreeviewSelect>>", self._on_editor_select)
        self.editor_tree.bind("<Double-1>", self._on_editor_double_click)
        # Drag to select a range of rows (Ctrl+drag adds to the selection;
        # plain/Shift/Ctrl clicks use the treeview's extended mode).
        self.editor_tree.bind("<ButtonPress-1>", self._on_tree_press)
        self.editor_tree.bind("<B1-Motion>", self._on_tree_drag)
        self.editor_tree.bind("<ButtonRelease-1>", self._on_tree_release)
        # Blue highlight for the fragment at the preview playhead — kept
        # distinct from the amber selection colour so both can show.
        self.editor_tree.tag_configure(
            "playing", background="#dbeafe", foreground=_TEXT
        )

        fields = ttk.Frame(editor)
        fields.columnconfigure(1, weight=1)
        ttk.Label(fields, text="Lyric:").grid(row=0, column=0, sticky="e", padx=(0, 4))
        self.f_lyric_var = tk.StringVar()
        self.f_lyric_entry = ttk.Entry(fields, textvariable=self.f_lyric_var, width=26)
        self.f_lyric_entry.grid(row=0, column=1, sticky="ew", padx=(0, 10))
        ttk.Label(fields, text="Start (s):").grid(row=0, column=2, sticky="e", padx=(0, 4))
        self.f_start_var = tk.StringVar()
        self.f_start_entry = ttk.Entry(fields, textvariable=self.f_start_var, width=9)
        self.f_start_entry.grid(row=0, column=3, sticky="w", padx=(0, 4))
        ttk.Button(fields, text="-0.1s", width=6, command=lambda: self._nudge_start(-0.1)).grid(row=0, column=4, padx=1)
        ttk.Button(fields, text="+0.1s", width=6, command=lambda: self._nudge_start(0.1)).grid(row=0, column=5, padx=1)
        ttk.Label(fields, text="Delay:").grid(row=1, column=0, sticky="e", padx=(0, 4), pady=(6, 0))
        self.f_delay_var = tk.StringVar()
        self.f_delay_entry = ttk.Entry(fields, textvariable=self.f_delay_var, width=8)
        self.f_delay_entry.grid(row=1, column=1, sticky="w", pady=(6, 0))
        for entry in (self.f_lyric_entry, self.f_start_entry, self.f_delay_entry):
            entry.bind(
                "<Return>",
                lambda _e: self._commit_editor_fields(silent=False),
            )
        self.f_newline_var = tk.BooleanVar(value=False)
        self.f_newline_check = ttk.Checkbutton(
            fields, text="Starts new line", variable=self.f_newline_var
        )
        self.f_newline_check.grid(row=1, column=2, columnspan=2, sticky="w", pady=(6, 0))
        ttk.Label(fields, text="Color:").grid(row=1, column=4, sticky="e", padx=(0, 4), pady=(6, 0))
        self.f_color_var = tk.StringVar(value="black")
        self.f_color_combo = ttk.Combobox(
            fields, textvariable=self.f_color_var, state="readonly", width=9,
            values=_COLOR_CHOICES,
        )
        self.f_color_combo.grid(row=1, column=5, sticky="w", pady=(6, 0))
        # Commit immediately when a color is picked from the dropdown —
        # focus-out alone is unreliable here (the combo keeps focus after
        # a selection, so batch color edits could be missed).
        self.f_color_combo.bind(
            "<<ComboboxSelected>>", lambda _e: self._commit_editor_fields()
        )
        # Auto-apply edits when a field loses focus (also on row switch,
        # via _on_editor_select) — no Apply click needed to avoid losing
        # changes, though the Apply button still works manually.
        for widget in (
            self.f_lyric_entry,
            self.f_start_entry,
            self.f_delay_entry,
            self.f_color_combo,
            self.f_newline_check,
        ):
            widget.bind("<FocusOut>", lambda _e: self._commit_editor_fields())

        # Two rows: clam buttons have a ~110px minimum width, so five in
        # one row overflow the editor pane and push Save JSON off-screen.
        edit_buttons = ttk.Frame(editor)
        edit_row_top = ttk.Frame(edit_buttons)
        edit_row_top.pack(fill="x", pady=(0, 4))
        self.apply_button = ttk.Button(
            edit_row_top, text="Apply", style="CompactAccent.TButton",
            command=lambda: self._apply_editor_edit(batch=True),
        )
        self.apply_button.pack(side="left", padx=(0, 4))
        ttk.Button(edit_row_top, text="Add", command=self._add_fragment).pack(side="left", padx=2)
        ttk.Button(edit_row_top, text="Duplicate", command=self._duplicate_fragment).pack(side="left", padx=2)
        edit_row_bottom = ttk.Frame(edit_buttons)
        edit_row_bottom.pack(fill="x")
        ttk.Button(edit_row_bottom, text="Sort", command=self._sort_fragments).pack(side="left", padx=2)
        ttk.Button(edit_row_bottom, text="Delete", command=self._delete_fragment).pack(side="left", padx=2)
        self.save_json_button = ttk.Button(
            edit_row_bottom, text="Save JSON", command=self._save_editor_json
        )
        self.save_json_button.pack(side="right", padx=2)
        self.publish_button = ttk.Button(
            edit_row_bottom, text="Publish", command=self._publish_editor_to_cloud
        )
        self.publish_button.pack(side="right", padx=2)

        shift_row = ttk.Frame(editor)
        ttk.Label(shift_row, text="Shift all (s):").pack(side="left", padx=(0, 4))
        self.shift_var = tk.StringVar(value="0.0")
        ttk.Entry(shift_row, textvariable=self.shift_var, width=7).pack(side="left", padx=2)
        ttk.Button(shift_row, text="Shift all", command=self._shift_all_fragments).pack(side="left", padx=6)
        ttk.Button(shift_row, text="Smooth", command=self._smooth_editor_delays).pack(side="left", padx=2)

        speed_row = ttk.Frame(editor)
        ttk.Label(speed_row, text="Speed (all):").pack(side="left", padx=(0, 4))
        self.char_speed_var = tk.StringVar(value="1.00")
        char_speed_entry = ttk.Entry(speed_row, textvariable=self.char_speed_var, width=7)
        char_speed_entry.pack(side="left", padx=2)
        char_speed_entry.bind("<Return>", lambda _e: self._scale_all_char_delays())
        ttk.Button(
            speed_row, text="Apply speed", command=self._scale_all_char_delays
        ).pack(side="left", padx=6)

        delay_row = ttk.Frame(editor)
        ttk.Label(delay_row, text="All delays =:").pack(side="left", padx=(0, 4))
        self.all_delay_var = tk.StringVar(value="0.08")
        all_delay_entry = ttk.Entry(delay_row, textvariable=self.all_delay_var, width=7)
        all_delay_entry.pack(side="left", padx=2)
        all_delay_entry.bind("<Return>", lambda _e: self._set_all_delays())
        ttk.Button(
            delay_row, text="Set all", command=self._set_all_delays
        ).pack(side="left", padx=6)

        shift_line_row = ttk.Frame(editor)
        ttk.Button(
            shift_line_row, text="Shift from line", command=self._shift_from_line
        ).pack(side="left", padx=2)
        ttk.Button(
            shift_line_row, text="Shift before line", command=self._shift_before_line
        ).pack(side="left", padx=2)

        # Dock the controls at the bottom of the editor section (packed
        # first, bottom-up) so Apply/fields/shift are always visible; the
        # tree above them takes the flexible space and scrolls internally.
        shift_row.pack(side="bottom", fill="x", padx=8, pady=(0, 6))
        shift_line_row.pack(side="bottom", fill="x", padx=8, pady=(2, 2))
        delay_row.pack(side="bottom", fill="x", padx=8, pady=(2, 2))
        speed_row.pack(side="bottom", fill="x", padx=8, pady=(2, 2))
        edit_buttons.pack(side="bottom", fill="x", padx=8, pady=(2, 2))
        fields.pack(side="bottom", fill="x", padx=8, pady=(2, 2))
        tree_frame.pack(fill="both", expand=True, padx=8, pady=(6, 4))

        self._log("Ready. Add MP3 files, optionally paste/fetch lyric text, then Generate.")

    def _on_wheel_any(self, event):
        """Scroll whichever pane is under the pointer (wheel anywhere).

        Handles X11 Button-4/5 and Windows/macOS MouseWheel, finds the
        deepest widget at the pointer via winfo_containing, and scrolls
        the nearest registered scrollable ancestor of it.
        """
        if getattr(event, "num", 0) == 4:
            delta = -1
        elif getattr(event, "num", 0) == 5:
            delta = 1
        else:
            delta = -1 if getattr(event, "delta", 0) > 0 else 1
        widget = self.winfo_containing(event.x_root, event.y_root)
        if widget is None:
            return None
        targets = {
            str(self._left_canvas): self._left_canvas,
            str(self.editor_tree): self.editor_tree,
            str(self.lyrics_text): self.lyrics_text,
            str(self.log_text): self.log_text,
            str(self.file_list): self.file_list,
        }
        path = str(widget)
        while path and path != ".":
            target = targets.get(path)
            if target is not None:
                target.yview_scroll(delta, "units")
                return "break"
            path = path.rsplit(".", 1)[0] if "." in path[1:] else ""
        return None

    def _place_left_sash(self):
        """Position the paned sash at ~56% so the left controls are visible.

        ttk.PanedWindow otherwise allocates the scrollable left pane its
        (tiny) requested width and squeezes it to a sliver, cutting off
        the song list and trim controls. Runs shortly after mapping;
        skipped once the window is too small to measure, then retried.
        """
        paned = getattr(self, "_paned", None)
        if paned is None:
            return
        width = paned.winfo_width()
        if width <= 1:
            self.after(100, self._place_left_sash)
            return
        pos = int(width * 0.56)
        try:
            self.tk.call(paned._w, "sashpos", 0, pos)
        except Exception:
            try:
                paned.sash_place(0, pos, 0)
            except Exception:
                pass

    # ---------- keyboard shortcuts ----------
    def _shortcut_focus_is_textual(self):
        return isinstance(
            self.focus_get(), (tk.Entry, tk.Text, ttk.Entry, ttk.Combobox)
        )

    def _on_space_shortcut(self, event):
        focused = self.focus_get()
        if isinstance(
            focused,
            (tk.Entry, tk.Text, ttk.Entry, ttk.Combobox, tk.Button, ttk.Button),
        ):
            return None
        if self._preview_fragments:
            self._toggle_preview_play()
            return "break"
        return None

    def _on_ctrl_d_shortcut(self, event):
        if self._shortcut_focus_is_textual():
            return None
        self._duplicate_fragment()
        return "break"

    def _on_undo_shortcut(self, event):
        if self._shortcut_focus_is_textual():
            return None
        self._undo_last_edit()
        return "break"

    def _on_delete_shortcut(self, event):
        if self._shortcut_focus_is_textual():
            return None
        self._delete_fragment()
        return "break"

    def _on_arrow_shortcut(self, event, delta):
        # The treeview handles arrows natively when it has focus (and
        # fires <<TreeviewSelect>>, which auto-commits); elsewhere, move
        # the editor selection ourselves.
        if self.focus_get() is self.editor_tree:
            return None
        if self._shortcut_focus_is_textual() or isinstance(
            self.focus_get(), (tk.Button, ttk.Button)
        ):
            return None
        if not self._edit_fragments:
            return None
        current = self._selected_index()
        if current is None:
            current = self._edit_index
        if current is None:
            new = 0 if delta > 0 else len(self._edit_fragments) - 1
        else:
            new = min(max(current + delta, 0), len(self._edit_fragments) - 1)
        self.editor_tree.selection_set(str(new))
        self.editor_tree.see(str(new))
        self._on_editor_select()
        return "break"

    def _select_fragment_at_preview(self, _event=None):
        """Select the fragment at the preview playhead (preview click)."""
        if not self._preview_fragments:
            return
        position = float(self.preview_scale_var.get())
        index = -1
        for i, frag in enumerate(self._preview_fragments):
            if float(frag.get("startTime", 0)) <= position:
                index = i
            else:
                break
        if index < 0 or index >= len(self._edit_fragments):
            return
        self.editor_tree.selection_set(str(index))
        self.editor_tree.see(str(index))
        self._on_editor_select()
        self._log(f"Selected fragment {index + 1} at the preview playhead.")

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
                    fragments, audio_path, out_path = payload
                    self._load_preview(fragments, audio_path)
                    self._load_editor(fragments, out_path)
                elif kind == "fetched_file":
                    path_str, title, artist = payload
                    path = Path(path_str)
                    if path.is_file():
                        if path not in self.files:
                            self.files.append(path)
                            self.file_list.insert("end", str(path))
                        self._select_file_at(self.files.index(path))
                    if title and not artist and " - " in title:
                        artist, title = (part.strip() for part in title.split(" - ", 1))
                    if title:
                        self.title_var.set(title)
                    if artist:
                        self.artist_var.set(artist)
                    self.download_button.config(state="normal")
                    self._log(f"Downloaded: {path.name} (added to song list)")
                elif kind == "published":
                    self.publish_button.config(state="normal")
                    self._log(payload)
                    messagebox.showinfo("Cloud library", payload)
                elif kind == "publish_failed":
                    self.publish_button.config(state="normal")
                    self._log(payload)
                    messagebox.showerror("Cloud library", payload)
                elif kind == "download_done":
                    self.download_button.config(state="normal")
                elif kind == "fetched":
                    self._set_lyrics_text(payload)
                    self.use_reference_var.set(True)
                    self._log("Lyrics fetched into the box — edit/trim lines, then Generate.")
                elif kind == "done":
                    self._running = False
                    self.generate_button.config(state="normal")
                    self.status_var.set("Done. Scrub the preview or edit fragments on the right.")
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

    @staticmethod
    def _read_prefs_file():
        try:
            data = json.loads(PREFS_PATH.read_text(encoding="utf-8"))
        except Exception:
            return {}
        return data if isinstance(data, dict) else {}

    def _apply_saved_prefs(self):
        prefs = self._prefs
        for var_name, key in (
            ("model_var", "model"),
            ("language_var", "language"),
            ("device_var", "device"),
            ("lead_in_var", "lead_in"),
            ("output_var", "output_dir"),
            ("download_dir_var", "download_dir"),
            ("library_var", "library_dir"),
        ):
            if key in prefs:
                getattr(self, var_name).set(str(prefs[key]))
        if "publish" in prefs:
            self.publish_var.set(bool(prefs["publish"]))
        if "dblclick_play" in prefs:
            self.dblclick_play_var.set(bool(prefs["dblclick_play"]))

    def _save_prefs(self):
        try:
            width, height = self.winfo_width(), self.winfo_height()
            data = {
                "model": self.model_var.get(),
                "language": self.language_var.get(),
                "device": self.device_var.get(),
                "lead_in": self.lead_in_var.get(),
                "output_dir": self.output_var.get(),
                "download_dir": self.download_dir_var.get(),
                "library_dir": self.library_var.get(),
                "publish": bool(self.publish_var.get()),
                "dblclick_play": bool(self.dblclick_play_var.get()),
                "width": width if width > 200 else self._prefs.get("width"),
                "height": height if height > 200 else self._prefs.get("height"),
            }
            PREFS_PATH.write_text(json.dumps(data, indent=2), encoding="utf-8")
        except Exception:
            pass

    def _on_close(self):
        self._save_prefs()
        self._stop_preview_playback()
        self._stop_preview_audio()
        self._stop_trim_playback(stop_audio=True)
        self.destroy()

    # ---------- file picking ----------
    def _add_files(self):
        picked = filedialog.askopenfilenames(
            title="Choose songs",
            initialdir=str(PROJECT_ROOT / "assets" / "songs"),
            filetypes=[("Audio", "*.mp3 *.wav"), ("All files", "*.*")],
        )
        first_new = len(self.files)
        for name in picked:
            path = Path(name)
            if path not in self.files:
                self.files.append(path)
                self.file_list.insert("end", str(path))
        if len(self.files) > first_new:
            self._select_file_at(first_new)

    def _add_folder(self):
        folder = filedialog.askdirectory(title="Choose folder of songs")
        if not folder:
            return
        first_new = len(self.files)
        for path in sorted(Path(folder).glob("*.mp3")) + sorted(Path(folder).glob("*.wav")):
            if path not in self.files:
                self.files.append(path)
                self.file_list.insert("end", str(path))
        if len(self.files) > first_new:
            self._select_file_at(first_new)

    def _remove_selected(self):
        removed = self.file_list.curselection()
        if not removed:
            # Fall back to the first song, mirroring _selected_file.
            removed = (0,) if self.files else ()
            if not removed:
                return
        first_removed = min(removed)
        for index in reversed(removed):
            self.file_list.delete(index)
            del self.files[index]
        if self.files:
            self._select_file_at(min(first_removed, len(self.files) - 1))
        else:
            self._on_song_selected()

    def _browse_output(self):
        picked = filedialog.askdirectory(title="Output folder")
        if picked:
            self.output_var.set(picked)

    def _browse_download_dir(self):
        picked = filedialog.askdirectory(title="Download folder")
        if picked:
            self.download_dir_var.set(picked)

    def _download_online(self):
        query = self.fetch_query_var.get().strip()
        if not query:
            messagebox.showwarning(
                "Fetch song", "Type a search (e.g. title artist) or paste a YouTube URL."
            )
            return
        folder = Path(self.download_dir_var.get().strip())
        folder.mkdir(parents=True, exist_ok=True)
        self.download_button.config(state="disabled")
        self._log(f"Downloading '{query}' into {folder} ...")
        threading.Thread(
            target=self._download_worker, args=(query, folder), daemon=True
        ).start()

    def _download_worker(self, query, folder):
        def log(message):
            self._queue.put(("log", message))

        try:
            import yt_dlp
        except ImportError:
            log("yt-dlp is not installed. Run: pip install yt-dlp")
            self._queue.put(("download_done", None))
            return
        opts = {
            "format": "bestaudio/best",
            "noplaylist": True,
            "quiet": True,
            "no_warnings": True,
            "outtmpl": str(folder / "%(title)s.%(ext)s"),
            "postprocessors": [
                {
                    "key": "FFmpegExtractAudio",
                    "preferredcodec": "mp3",
                    "preferredquality": "128",
                }
            ],
        }
        # YouTube format deciphering needs a JS runtime; use Node if present
        # (without it, downloads fail with HTTP 403).
        node = _find_node()
        if node:
            opts["js_runtimes"] = {"node": {"path": node}}
        else:
            log(
                "(Node.js not found — YouTube downloads will likely fail "
                "with HTTP 403. Install Node.js and restart the generator.)"
            )
        # Some networks/IPs get HTTP 403 from the default client mix's media
        # URLs even with Node deciphering; the visionos client serves the
        # same formats without that block. Download each resolved result
        # URL directly, trying visionos first and then the default client.
        targets = _search_targets(yt_dlp, opts, query)
        client_attempts = [
            (
                "visionos",
                {
                    "extractor_args": {
                        "youtube": {"player_client": ["visionos"]},
                    },
                },
            ),
            ("default", {}),
        ]
        error = None
        attempt_number = 0
        for target in targets:
            for client_name, extra_opts in client_attempts:
                attempt_number += 1
                attempt_opts = {**opts, **extra_opts}
                try:
                    with yt_dlp.YoutubeDL(attempt_opts) as ydl:
                        info = ydl.extract_info(target, download=True)
                        # Search queries return a playlist whose title is
                        # the query itself; the downloaded file is named
                        # after the first entry, so resolve from there.
                        entries = info.get("entries") or []
                        entry = entries[0] if entries else info
                        final_path = Path(ydl.prepare_filename(entry)).with_suffix(".mp3")
                        if not final_path.is_file():
                            mp3s = sorted(
                                folder.glob("*.mp3"),
                                key=lambda p: p.stat().st_mtime,
                            )
                            if mp3s:
                                final_path = mp3s[-1]
                        title = entry.get("title") or info.get("title") or ""
                        artist = (
                            entry.get("uploader")
                            or entry.get("creator")
                            or info.get("uploader")
                            or info.get("creator")
                            or ""
                        )
                    error = None
                    break
                except Exception as attempt_error:
                    error = attempt_error
                    log(
                        f"Download attempt {attempt_number} ({client_name}) "
                        f"failed ({attempt_error}); retrying..."
                    )
                    time.sleep(1)
            if error is None:
                break
        if error is not None:
            log(f"Download failed: {error}")
            log("(YouTube sometimes blocks bots — try again, or download the MP3 yourself and Add files.)")
            self._queue.put(("download_done", None))
            return
        self._queue.put(("fetched_file", (str(final_path), title, artist)))

    def _trim_selected(self):
        source = self._selected_file()
        if source is None:
            messagebox.showwarning("Trim", "Add a song to the list first.")
            return
        try:
            start = float(self.trim_start_var.get().replace(",", ".") or 0)
        except ValueError:
            messagebox.showwarning("Trim", "Start must be a number of seconds.")
            return
        end_text = self.trim_end_var.get().strip()
        end = None
        if end_text:
            try:
                end = float(end_text.replace(",", "."))
            except ValueError:
                messagebox.showwarning("Trim", "End must be a number of seconds (or blank).")
                return
        if start < 0 or (end is not None and end <= start):
            messagebox.showwarning("Trim", "Enter a valid range: start < end.")
            return

        output = source.with_name(f"{source.stem} (trimmed).mp3")
        cmd = ["ffmpeg", "-y", "-i", str(source)]
        if start > 0:
            cmd += ["-ss", str(start)]
        if end is not None:
            cmd += ["-t", str(end - start)]
        cmd += ["-c:a", "libmp3lame", "-b:a", "128k", str(output)]
        self._log(f"Trimming {source.name} ({start}s" + (f"-{end}s" if end else "-end") + ") ...")
        try:
            result = subprocess.run(cmd, capture_output=True, text=True, timeout=600)
        except Exception as error:
            messagebox.showerror("Trim", f"ffmpeg failed to run: {error}")
            return
        if result.returncode != 0:
            tail = (result.stderr or "")[-600:]
            messagebox.showerror("Trim", f"ffmpeg failed:\n{tail}")
            self._log(f"Trim failed:\n{tail}")
            return
        if output.is_file() and output not in self.files:
            self.files.append(output)
            self.file_list.insert("end", str(output))
            index = self.files.index(output)
            self.file_list.selection_set(index)
            self.file_list.see(index)
            self._on_song_selected()
        self._log(f"Trimmed file added: {output.name}")

    # ---------- trim player (audition the selected song while trimming) ----------
    def _audio_duration(self, path):
        key = str(path)
        if key in self._duration_cache:
            return self._duration_cache[key]
        duration = 0.0
        try:
            result = subprocess.run(
                [
                    "ffprobe", "-v", "error", "-show_entries", "format=duration",
                    "-of", "csv=p=0", key,
                ],
                capture_output=True, text=True, timeout=30,
            )
            duration = float(result.stdout.strip())
        except Exception:
            duration = 0.0
        self._duration_cache[key] = duration
        return duration

    def _selected_file(self):
        selection = self.file_list.curselection()
        if selection:
            index = selection[0]
            return self.files[index] if 0 <= index < len(self.files) else None
        # Nothing highlighted (newly added songs aren't auto-selected by
        # every path, and removal clears the selection) — fall back to the
        # first song so Play/Trim work whenever the list is non-empty.
        return self.files[0] if self.files else None

    def _select_file_at(self, index):
        if not (0 <= index < len(self.files)):
            return
        self.file_list.selection_clear(0, "end")
        self.file_list.selection_set(index)
        self.file_list.activate(index)
        self.file_list.see(index)
        self._on_song_selected()

    def _on_song_selected(self):
        self._stop_trim_playback(stop_audio=True)
        source = self._selected_file()
        self._trim_duration = self._audio_duration(source) if source else 0.0
        self.trim_scale.config(to=max(self._trim_duration, 1.0))
        self.trim_scale_var.set(0.0)
        self._update_trim_time()
        path_key = str(source) if source else None
        if path_key != self._waveform_path:
            self._waveform_path = path_key
            self._waveform_samples = (
                self._load_waveform_samples(source) if source else np.empty(0, dtype=np.int16)
            )
            self._waveform_played_x = -1
        self._draw_waveform()

    def _load_waveform_samples(self, source):
        try:
            key = (str(source), source.stat().st_mtime)
        except Exception:
            key = (str(source), None)
        if key in self._waveform_cache:
            return self._waveform_cache[key]
        samples = _decode_waveform_samples(source)
        self._waveform_cache[key] = samples
        return samples

    def _draw_waveform(self):
        canvas = getattr(self, "waveform_canvas", None)
        if canvas is None:
            return
        width = canvas.winfo_width()
        height = canvas.winfo_height()
        if width < 10 or height < 10:
            return
        canvas.delete("all")
        mid = height / 2
        canvas.create_line(0, mid, width, mid, fill=_BORDER)
        samples = self._waveform_samples
        if samples.size == 0 or self._trim_duration <= 0:
            self._waveform_played_x = -1
            return
        position = float(self.trim_scale_var.get())
        played_x = int(width * min(max(position / self._trim_duration, 0.0), 1.0))
        self._waveform_played_x = played_x
        bucket = max(1, len(samples) // width)
        for x in range(width):
            segment = samples[x * bucket:(x + 1) * bucket]
            if segment.size == 0:
                continue
            amp = float(np.max(np.abs(segment.astype(np.float32)))) / 32768.0
            pinch = amp * (height / 2 - 3)
            color = _ACCENT if x <= played_x else "#aebfd1"
            canvas.create_line(x, mid - pinch, x, mid + pinch, fill=color)

    def _on_waveform_click(self, event):
        width = self.waveform_canvas.winfo_width()
        if width <= 0 or self._trim_duration <= 0:
            return
        fraction = min(max(event.x / width, 0.0), 1.0)
        self.trim_scale_var.set(fraction * self._trim_duration)
        self._update_trim_time()
        self._on_trim_scrub_end()

    def _update_trim_time(self):
        position = float(self.trim_scale_var.get())
        self.trim_time_var.set(f"{position:.1f}s / {self._trim_duration:.1f}s")
        if self._trim_duration > 0:
            canvas = getattr(self, "waveform_canvas", None)
            if canvas is not None and canvas.winfo_width() > 0:
                played_x = int(
                    canvas.winfo_width()
                    * min(max(position / self._trim_duration, 0.0), 1.0)
                )
                if played_x != self._waveform_played_x:
                    self._draw_waveform()

    def _capture_trim_point(self, start=True):
        position = float(self.trim_scale_var.get())
        if start:
            self.trim_start_var.set(f"{position:.1f}")
            self._log(f"Trim start set to {position:.1f}s")
        else:
            self.trim_end_var.set(f"{position:.1f}")
            self._log(f"Trim end set to {position:.1f}s")

    def _stop_trim_playback(self, stop_audio=False):
        self._trim_playing = False
        self._trim_scrubbing = False
        if self._trim_after is not None:
            try:
                self.after_cancel(self._trim_after)
            except Exception:
                pass
            self._trim_after = None
        self.trim_play_button.config(text="Play selected")
        if stop_audio and self._pygame is not None:
            try:
                self._pygame.mixer.music.stop()
            except Exception:
                pass
            self._trim_audio_loaded = None
            self._trim_audio_paused = False
            self._trim_audio_playing = False
            self._trim_needs_seek = False

    def _toggle_trim_play(self):
        if self._trim_playing:
            self._trim_start_offset = float(self.trim_scale_var.get())
            self._stop_trim_playback()
            if self._pygame is not None and self._trim_audio_playing:
                try:
                    self._pygame.mixer.music.pause()
                except Exception:
                    pass
                self._trim_audio_paused = True
                self._trim_audio_playing = False
            return

        source = self._selected_file()
        if source is None:
            messagebox.showwarning("Trim player", "Add a song to the list first.")
            return
        self._on_song_selected() if self._trim_duration == 0 else None
        # The calculator preview and trim player share the one music channel.
        # Stopping the preview stops the channel outright — including a
        # paused trim track — so invalidate the trim audio state here;
        # otherwise resume would unpause() a stopped stream (silence).
        self._stop_preview_playback()
        self._trim_audio_loaded = None
        self._trim_audio_paused = False
        self._trim_audio_playing = False
        self._trim_needs_seek = False
        pygame = self._ensure_pygame()
        if pygame is None:
            return
        position = float(self.trim_scale_var.get())
        try:
            if self._trim_audio_loaded != str(source):
                pygame.mixer.music.load(str(source))
                self._trim_audio_loaded = str(source)
                pygame.mixer.music.play(start=max(position, 0.0))
            elif self._trim_needs_seek:
                pygame.mixer.music.play(start=max(position, 0.0))
            elif self._trim_audio_paused:
                pygame.mixer.music.unpause()
            elif not self._trim_audio_playing:
                pygame.mixer.music.play(start=max(position, 0.0))
            self._trim_audio_paused = False
            self._trim_audio_playing = True
            self._trim_needs_seek = False
        except Exception as error:
            self._log(f"Could not play selected song: {error}")
            return
        self._trim_playing = True
        self._trim_start_offset = position
        self._trim_started_at = time.monotonic()
        self.trim_play_button.config(text="Pause")
        self._trim_tick()

    def _trim_tick(self):
        if not self._trim_playing:
            return
        if self._trim_scrubbing:
            self._trim_after = self.after(50, self._trim_tick)
            return
        position = self._trim_start_offset + (time.monotonic() - self._trim_started_at)
        if self._trim_duration > 0 and position >= self._trim_duration:
            self.trim_scale_var.set(self._trim_duration)
            self._update_trim_time()
            self._stop_trim_playback(stop_audio=True)
            return
        self.trim_scale_var.set(position)
        self._update_trim_time()
        self._trim_after = self.after(50, self._trim_tick)

    def _on_trim_scrub_start(self):
        self._trim_scrubbing = True

    def _on_trim_scrub_end(self):
        self._trim_scrubbing = False
        self._update_trim_time()
        position = max(float(self.trim_scale_var.get()), 0.0)
        self._trim_start_offset = position
        self._trim_started_at = time.monotonic()
        if self._pygame is None:
            return
        try:
            if self._trim_audio_playing:
                self._pygame.mixer.music.play(start=position)
                self._trim_audio_paused = False
                self._trim_needs_seek = False
            elif self._trim_audio_loaded is not None:
                self._pygame.mixer.music.play(start=position)
                self._pygame.mixer.music.pause()
                self._trim_audio_paused = True
                self._trim_needs_seek = False
            else:
                self._trim_needs_seek = True
        except Exception:
            self._trim_needs_seek = True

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

    # ---------- preview (text + audio) ----------
    def _ensure_pygame(self):
        if self._pygame is not None:
            return self._pygame
        try:
            import pygame

            if not pygame.mixer.get_init():
                pygame.mixer.init()
            self._pygame = pygame
            return pygame
        except Exception as error:
            self._log(
                f"Audio preview unavailable ({error}). "
                "Install with: pip install pygame"
            )
            return None

    def _stop_preview_audio(self):
        if self._pygame is not None:
            try:
                self._pygame.mixer.music.stop()
            except Exception:
                pass
        self._preview_audio_loaded = None
        self._preview_audio_paused = False
        self._preview_audio_playing = False
        self._preview_needs_seek = False

    def _load_preview(self, fragments, audio_path=None):
        self._stop_preview_playback()
        self._stop_preview_audio()
        self._preview_fragments = fragments or []
        self._preview_duration = _preview_duration(fragments)
        self._preview_audio_path = str(audio_path) if audio_path else None
        self.preview_scale.config(to=max(self._preview_duration, 1.0))
        self.preview_scale_var.set(0.0)
        self._update_preview()
        if self._preview_audio_path and Path(self._preview_audio_path).is_file():
            self._log(f"Preview ready: {Path(self._preview_audio_path).name}")
        elif self._preview_fragments:
            self._log("Preview ready (no audio file found — text only).")

    def _load_timing_json(self, path):
        """Load a timing JSON into preview + editor, finding its MP3."""
        try:
            fragments = json.loads(path.read_text(encoding="utf-8"))
        except Exception as error:
            messagebox.showerror("Preview", f"Could not read that JSON: {error}")
            return False
        if not isinstance(fragments, list):
            messagebox.showerror("Preview", "That JSON is not a fragment list.")
            return False
        audio_path = None
        for candidate in (
            path.with_suffix(".mp3"),
            path.parent.parent / "songs" / (path.stem + ".mp3"),
            PROJECT_ROOT / "assets" / "songs" / (path.stem + ".mp3"),
        ):
            if candidate.is_file():
                audio_path = candidate
                break
        if audio_path is None:
            for path_in_list in self.files:
                if path_in_list.stem == path.stem:
                    audio_path = path_in_list
                    break
        self._load_preview(fragments, audio_path)
        self._load_editor(fragments, str(path))
        return True

    def _load_preview_file(self):
        picked = filedialog.askopenfilename(
            title="Timing JSON to preview/edit",
            initialdir=str(SCRIPT_DIR / "output"),
            filetypes=[("Timing JSON", "*.json"), ("All files", "*.*")],
        )
        if not picked:
            return
        self._load_timing_json(Path(picked))

    def _open_from_library(self):
        """Open an already-uploaded cloud song for editing.

        Picks the MP3 from the library's songs/ folder and loads its
        timing JSON from json/ alongside it. Republishing afterwards
        replaces the same entry (matched by filename stem) — no need
        to delete anything first.
        """
        library = Path(self.library_var.get().strip() or str(DEFAULT_LIBRARY))
        songs_dir = library / "songs"
        picked = filedialog.askopenfilename(
            title="Open cloud library song",
            initialdir=str(songs_dir if songs_dir.is_dir() else DEFAULT_LIBRARY / "songs"),
            filetypes=[("Audio", "*.mp3 *.wav"), ("All files", "*.*")],
        )
        if not picked:
            return
        audio = Path(picked)
        if audio.parent.name == "songs":
            json_path = audio.parent.parent / "json" / (audio.stem + ".json")
        else:
            json_path = audio.with_suffix(".json")
        if audio not in self.files:
            self.files.append(audio)
            self.file_list.insert("end", str(audio))
        self._select_file_at(self.files.index(audio))
        if not json_path.is_file():
            messagebox.showwarning(
                "Cloud library",
                f"No timing JSON found for this song yet:\n{json_path}\n\n"
                "Add it like a new song (the MP3 is in the list above).",
            )
            return
        if self._load_timing_json(json_path):
            self._preview_audio_path = str(audio)
            self._log(
                f"Opened '{audio.name}' from the cloud library — edit "
                "the timings, then Publish to replace the uploaded song."
            )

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
        # Highlight the fragment at the playhead in the editor (blue
        # "playing" tag, distinct from the amber selection colour).
        index = -1
        for i, frag in enumerate(self._preview_fragments):
            if float(frag.get("startTime", 0)) <= position:
                index = i
            else:
                break
        if index != self._playing_row:
            if self._playing_row is not None:
                try:
                    self.editor_tree.item(str(self._playing_row), tags=())
                except Exception:
                    pass
            self._playing_row = index if index >= 0 else None
            if 0 <= index < len(self._edit_fragments):
                try:
                    self.editor_tree.item(str(index), tags=("playing",))
                    if self._preview_playing:
                        self.editor_tree.see(str(index))
                except Exception:
                    pass

    def _start_preview_audio(self, position):
        pygame = self._ensure_pygame()
        if pygame is None or not self._preview_audio_path:
            return
        # Share the single music channel with the trim player. Stopping it
        # kills any paused preview track too, so invalidate the preview
        # audio state; otherwise resume would unpause() a stopped stream.
        self._stop_trim_playback(stop_audio=True)
        self._preview_audio_loaded = None
        self._preview_audio_paused = False
        self._preview_audio_playing = False
        self._preview_needs_seek = False
        try:
            if self._preview_audio_loaded != self._preview_audio_path:
                pygame.mixer.music.load(self._preview_audio_path)
                self._preview_audio_loaded = self._preview_audio_path
                pygame.mixer.music.play(start=max(position, 0.0))
            elif self._preview_needs_seek:
                pygame.mixer.music.play(start=max(position, 0.0))
            elif self._preview_audio_paused:
                pygame.mixer.music.unpause()
            elif not self._preview_audio_playing:
                pygame.mixer.music.play(start=max(position, 0.0))
            self._preview_audio_paused = False
            self._preview_audio_playing = True
            self._preview_needs_seek = False
        except Exception as error:
            self._log(f"Could not play preview audio: {error}")

    def _pause_preview_audio(self):
        if self._pygame is not None and self._preview_audio_playing:
            try:
                self._pygame.mixer.music.pause()
            except Exception:
                pass
            self._preview_audio_paused = True
            self._preview_audio_playing = False

    def _on_scrub_start(self):
        # While dragging, the playback tick must not advance the position —
        # otherwise it fights the drag and snaps the slider back.
        self._preview_scrubbing = True

    def _on_scrub_end(self):
        self._preview_scrubbing = False
        self._update_preview()
        position = max(float(self.preview_scale_var.get()), 0.0)
        if self._pygame is None or not self._preview_audio_path:
            return
        try:
            if self._preview_audio_playing:
                # Restart playback at the scrubbed position (one clean seek
                # on release, instead of touching audio during the drag).
                self._pygame.mixer.music.play(start=position)
                self._preview_audio_paused = False
                self._preview_needs_seek = False
            elif self._preview_audio_loaded == self._preview_audio_path:
                # Paused: move the playback head now (play + immediate
                # pause) so resume continues from the scrubbed spot.
                self._pygame.mixer.music.play(start=position)
                self._pygame.mixer.music.pause()
                self._preview_audio_paused = True
                self._preview_needs_seek = False
            else:
                self._preview_needs_seek = True
        except Exception:
            self._preview_needs_seek = True

    def _toggle_preview_play(self):
        if self._preview_playing:
            self._stop_preview_playback(pause_audio=True)
            return
        if not self._preview_fragments:
            messagebox.showwarning(
                "Preview", "Generate timings first, or load a JSON to preview."
            )
            return
        position = float(self.preview_scale_var.get())
        if position >= self._preview_duration:
            position = 0.0
            self.preview_scale_var.set(0.0)
        self._preview_playing = True
        self.preview_play_button.config(text="Pause")
        self._start_preview_audio(position)
        self._preview_tick()

    def _stop_preview_playback(self, pause_audio=False):
        self._preview_playing = False
        self._preview_scrubbing = False
        if self._preview_after is not None:
            try:
                self.after_cancel(self._preview_after)
            except Exception:
                pass
            self._preview_after = None
        self.preview_play_button.config(text="Play")
        if pause_audio:
            self._pause_preview_audio()
        else:
            self._stop_preview_audio()

    def _preview_tick(self):
        if not self._preview_playing:
            return
        if self._preview_scrubbing:
            # Hold position while the user drags; resume advancing on release.
            self._preview_after = self.after(50, self._preview_tick)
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

    # ---------- fragment editor ----------
    def _load_editor(self, fragments, source_path=None):
        self._edit_fragments = [dict(f) for f in (fragments or [])]
        self._edit_source_path = source_path
        self._edit_index = None
        self._undo_stack = []
        self._loaded_field_values = None
        self._populate_editor()
        self._clear_editor_fields()

    def _populate_editor(self):
        # Repopulating changes the selection, which would fire
        # <<TreeviewSelect>> and can ping-pong with _on_editor_select's
        # auto-apply. Suppress selection events while rebuilding.
        self.editor_tree.unbind("<<TreeviewSelect>>")
        try:
            for item in self.editor_tree.get_children():
                self.editor_tree.delete(item)
            for i, frag in enumerate(self._edit_fragments):
                self.editor_tree.insert(
                    "",
                    "end",
                    iid=str(i),
                    values=(
                        i + 1,
                        frag.get("lyric", ""),
                        f"{float(frag.get('startTime', 0)):.2f}",
                        f"{float(frag.get('charDelay', 0.07)):.3f}",
                        "✓" if frag.get("newLine") else "",
                        frag.get("color", "black"),
                    ),
                )
            self._playing_row = None
            self._clear_pending_duplicate()
            if self._edit_index is not None and 0 <= self._edit_index < len(
                self._edit_fragments
            ):
                self.editor_tree.selection_set(str(self._edit_index))
                self.editor_tree.see(str(self._edit_index))
        finally:
            self.editor_tree.bind("<<TreeviewSelect>>", self._on_editor_select)

    def _clear_editor_fields(self):
        self._loaded_field_values = None
        self.f_lyric_var.set("")
        self.f_start_var.set("")
        self.f_delay_var.set("")
        self.f_newline_var.set(False)
        self.f_color_var.set("black")

    def _selected_index(self):
        selection = self.editor_tree.selection()
        if not selection:
            return self._edit_index
        try:
            return int(selection[0])
        except ValueError:
            return self._edit_index

    def _row_at_y(self, y):
        item = self.editor_tree.identify_row(y)
        if item:
            try:
                return int(item)
            except ValueError:
                return None
        best, best_dist = None, None
        for iid in self.editor_tree.get_children():
            bbox = self.editor_tree.bbox(iid)
            if not bbox:
                continue
            top, bottom = bbox[1], bbox[1] + bbox[3]
            dist = 0 if top <= y < bottom else min(abs(y - top), abs(y - bottom))
            if best_dist is None or dist < best_dist:
                best, best_dist = int(iid), dist
        return best

    def _on_tree_press(self, event):
        self._drag_anchor = self._row_at_y(event.y)
        self._drag_snapshot = self.editor_tree.selection()
        self._drag_add_mode = bool(event.state & 0x04)  # ControlMask
        self._drag_moved = False

    def _on_tree_drag(self, event):
        if self._drag_anchor is None:
            return None
        row = self._row_at_y(event.y)
        if row is None:
            return None
        lo, hi = min(self._drag_anchor, row), max(self._drag_anchor, row)
        rng = [str(i) for i in range(lo, hi + 1)]
        if self._drag_add_mode:
            merged = sorted(
                {int(i) for i in self._drag_snapshot} | {int(i) for i in rng}
            )
            desired = tuple(str(i) for i in merged)
        else:
            desired = tuple(rng)
        if self.editor_tree.selection() != desired:
            self.editor_tree.selection_set(desired)
        self._drag_moved = True
        return None

    def _on_tree_release(self, event):
        moved = self._drag_moved
        self._drag_anchor = None
        self._drag_moved = False
        # Stop the treeview's own release handling from collapsing a
        # completed drag range back to a single row.
        return "break" if moved else None

    def _on_editor_double_click(self, event):
        """Seek the preview playhead to the double-clicked fragment.

        While paused this only seeks (next Play starts there), unless the
        "Play on double-click" toggle is on. While playing, playback
        continues from the new position.
        """
        item = self.editor_tree.identify_row(event.y)
        if not item:
            return
        try:
            index = int(item)
        except ValueError:
            return
        if not (0 <= index < len(self._edit_fragments)):
            return
        self._refresh_preview_from_edit()
        start = float(self._edit_fragments[index].get("startTime", 0))
        self.preview_scale_var.set(start)
        if self._preview_playing:
            self._preview_needs_seek = True
            self._start_preview_audio(start)
            self._update_preview()
        elif self.dblclick_play_var.get():
            self._toggle_preview_play()
        else:
            self._preview_needs_seek = True
            self._update_preview()

    def _load_fields_from(self, index):
        frag = self._edit_fragments[index]
        self.f_lyric_var.set(frag.get("lyric", ""))
        self.f_start_var.set(f"{float(frag.get('startTime', 0)):.2f}")
        self.f_delay_var.set(f"{float(frag.get('charDelay', 0.07)):.3f}")
        self.f_newline_var.set(bool(frag.get("newLine")))
        color = frag.get("color", "black")
        self.f_color_var.set(color if color in _COLOR_CHOICES else "black")
        # Baseline for batch edits: only attributes the user actually
        # changes from these loaded values are stamped onto the other
        # selected rows; untouched attributes keep each row's own values.
        self._loaded_field_values = {
            "lyric": frag.get("lyric", ""),
            "startTime": round(float(frag.get("startTime", 0)), 3),
            "charDelay": round(float(frag.get("charDelay", 0.07) or 0.07), 4),
            "newLine": bool(frag.get("newLine", False)),
            "color": color if color in _COLOR_CHOICES else "black",
        }
        # Selection these fields were loaded for (used to batch-commit
        # to the right rows when the selection changes mid-edit).
        tree = getattr(self, "editor_tree", None)
        if tree is not None:
            self._field_selection = tuple(
                int(i) for i in tree.selection() if i.isdigit()
            )

    def _values_match_fragment(self, index, values):
        frag = self._edit_fragments[index]
        color = frag.get("color", "black")
        expected_color = color if color in _COLOR_CHOICES else "black"
        return (
            values["lyric"] == frag.get("lyric", "")
            and values["startTime"] == round(float(frag.get("startTime", 0)), 3)
            and values["charDelay"]
            == round(float(frag.get("charDelay", 0.07) or 0.07), 4)
            and values["newLine"] == bool(frag.get("newLine", False))
            and values["color"] == expected_color
        )

    def _fields_match_fragment(self, index):
        try:
            values = {
                "lyric": self.f_lyric_var.get(),
                "startTime": round(
                    float(self.f_start_var.get().replace(",", ".")), 3
                ),
                "charDelay": round(
                    float(self.f_delay_var.get().replace(",", ".")), 4
                ),
                "newLine": bool(self.f_newline_var.get()),
                "color": self.f_color_var.get(),
            }
        except (ValueError, AttributeError):
            return False
        return self._values_match_fragment(index, values)

    def _commit_editor_fields(
        self, *, jump_preview=True, silent=True, batch=True, batch_targets=None
    ):
        """Auto-apply pending field edits to the loaded fragment.

        Returns True when there is nothing to commit or the commit
        succeeded; on invalid values the fields are reverted to the
        fragment's saved values.
        """
        if self._edit_index is None or not (
            0 <= self._edit_index < len(self._edit_fragments)
        ):
            return True
        ok = self._apply_editor_edit(
            silent=silent,
            index=self._edit_index,
            jump_preview=jump_preview,
            batch=batch,
            batch_targets=batch_targets,
        )
        if not ok:
            self._load_fields_from(self._edit_index)
        return ok

    def _push_undo_snapshot(self):
        self._undo_stack.append(
            ([dict(f) for f in self._edit_fragments], self._edit_index)
        )
        if len(self._undo_stack) > 50:
            del self._undo_stack[0]

    def _undo_last_edit(self):
        if not self._undo_stack:
            self._log("Nothing to undo.")
            return False
        fragments, index = self._undo_stack.pop()
        self._edit_fragments = [dict(f) for f in fragments]
        self._edit_index = (
            index
            if index is not None and 0 <= index < len(self._edit_fragments)
            else None
        )
        self._clear_pending_duplicate()
        self._populate_editor()
        self._refresh_preview_from_edit()
        if self._edit_index is not None:
            self._load_fields_from(self._edit_index)
        else:
            self._clear_editor_fields()
        self._log("Undid last edit (Save JSON to persist).")
        return True

    def _on_editor_select(self, _event=None):
        if getattr(self, "_in_editor_select", False):
            return
        selection = self.editor_tree.selection()
        if not selection:
            return
        try:
            index = int(selection[0])
        except (TypeError, ValueError):
            return
        if not (0 <= index < len(self._edit_fragments)):
            return
        self._in_editor_select = True
        try:
            current = self._edit_index
            pending_anchor = self._pending_duplicate_anchor
            inserted = False
            if (
                current is not None
                and 0 <= current < len(self._edit_fragments)
                and (index != current or len(selection) > 1 or pending_anchor is not None)
            ):
                if (
                    pending_anchor is not None
                    and self._fields_match_fragment(pending_anchor)
                ):
                    # Staged duplicate was never edited: cancel it instead
                    # of inserting an exact copy on selection change.
                    self._clear_pending_duplicate()
                    pending_anchor = None
                elif not self._commit_editor_fields(
                    jump_preview=False,
                    batch=True,
                    batch_targets=getattr(self, "_field_selection", None),
                ):
                    messagebox.showwarning(
                        "Editor",
                        "Fix the start/delay values before switching rows.",
                    )
                    if self.editor_tree.selection() != (str(current),):
                        self.editor_tree.selection_set(str(current))
                    self._load_fields_from(current)
                    return
                else:
                    inserted = pending_anchor is not None
            if inserted:
                # The commit inserted the staged copy after its anchor,
                # shifting every clicked row below it down by one.
                selection = tuple(
                    str(int(item) + 1) if int(item) > pending_anchor else item
                    for item in selection
                )
                index = int(selection[0])
            # Restore the (possibly remapped) user selection — a commit
            # repopulates the tree and resets selection to _edit_index.
            # Guarded: re-setting the same selection re-fires
            # <<TreeviewSelect>> and would loop handler -> commit -> set.
            if self.editor_tree.selection() != selection:
                self.editor_tree.selection_set(selection)
            self.editor_tree.see(str(index))
            self._edit_index = index
            self._load_fields_from(index)
        finally:
            self._in_editor_select = False

    def _parse_field_float(self, value, label):
        try:
            return float(value.replace(",", "."))
        except (ValueError, AttributeError):
            messagebox.showwarning("Editor", f"Enter a valid number for {label}.")
            return None

    def _nudge_start(self, delta):
        current = self._parse_field_float(self.f_start_var.get(), "start time")
        if current is None:
            return
        self.f_start_var.set(f"{max(0.0, current + delta):.2f}")
        # Nudges apply immediately so the table/preview actually move
        # (to every selected fragment when several rows are selected).
        self._apply_editor_edit(batch=True)

    def _apply_editor_edit(
        self,
        *,
        silent=False,
        index=None,
        jump_preview=True,
        batch=False,
        batch_targets=None,
    ):
        if index is None:
            index = self._selected_index()
        if index is None or not (0 <= index < len(self._edit_fragments)):
            if not silent:
                messagebox.showwarning("Editor", "Select a fragment row first.")
            return False
        lyric = self.f_lyric_var.get()
        try:
            start = float(self.f_start_var.get().replace(",", "."))
            delay = float(self.f_delay_var.get().replace(",", "."))
        except (ValueError, AttributeError):
            if not silent:
                messagebox.showwarning(
                    "Editor", "Start and char delay must be numbers."
                )
            return False
        if not lyric.strip() or start < 0 or delay <= 0:
            if not silent:
                messagebox.showwarning(
                    "Editor",
                    "Lyric text can't be empty, start must be ≥ 0 and char delay > 0.",
                )
            return False
        new_values = {
            "lyric": lyric,
            "startTime": round(start, 3),
            "charDelay": round(delay, 4),
            "newLine": bool(self.f_newline_var.get()),
            "color": self.f_color_var.get(),
        }
        batch_count = 1
        inserted_anchor = None
        if batch_targets is not None:
            targets = [
                i for i in batch_targets if 0 <= i < len(self._edit_fragments)
            ]
        else:
            targets = self._selected_indices() if batch else [index]
        if (
            self._pending_duplicate_anchor is not None
            and index == self._pending_duplicate_anchor
        ):
            # Applying a staged duplicate (Apply button, Enter, focus-out,
            # or switching rows after editing): insert the copy after its
            # anchor row, then fall through to write the field values
            # into it (below), selecting the inserted fragment.
            self._push_undo_snapshot()
            anchor = self._pending_duplicate_anchor
            self._edit_fragments.insert(anchor + 1, dict(self._edit_fragments[anchor]))
            index = anchor + 1
            inserted_anchor = anchor
            self._clear_pending_duplicate()
        elif len(targets) > 1:
            # Batch-edit the whole selection, per attribute: only values
            # the user actually changed (vs the loaded baseline) are
            # stamped onto the other rows — untouched attributes keep
            # each row's own values. Lyric goes to the first row only;
            # start shifts every selected row by the first row's delta
            # (preserving spacing).
            first = targets[0]
            loaded = getattr(self, "_loaded_field_values", None) or {}
            dirty = {
                "charDelay": loaded.get("charDelay") != new_values["charDelay"],
                "color": loaded.get("color") != new_values["color"],
                "newLine": loaded.get("newLine") != new_values["newLine"],
            }
            delta_start = round(
                new_values["startTime"]
                - round(float(self._edit_fragments[first].get("startTime", 0)), 3),
                3,
            )

            def _color_of(i):
                color = self._edit_fragments[i].get("color", "black")
                return color if color in _COLOR_CHOICES else "black"

            def _would_change(i):
                if i == first:
                    return not self._values_match_fragment(i, new_values)
                frag_i = self._edit_fragments[i]
                if delta_start != 0:
                    return True
                if (
                    dirty["charDelay"]
                    and round(float(frag_i.get("charDelay", 0.07) or 0.07), 4)
                    != new_values["charDelay"]
                ):
                    return True
                if dirty["color"] and _color_of(i) != new_values["color"]:
                    return True
                if (
                    dirty["newLine"]
                    and bool(frag_i.get("newLine", False)) != new_values["newLine"]
                ):
                    return True
                return False

            if not any(_would_change(i) for i in targets):
                return True
            self._push_undo_snapshot()
            for i in targets:
                frag_i = dict(self._edit_fragments[i])
                if i == first:
                    frag_i.update(new_values)
                else:
                    frag_i["startTime"] = round(
                        max(
                            0.0,
                            float(frag_i.get("startTime", 0)) + delta_start,
                        ),
                        3,
                    )
                    if dirty["charDelay"]:
                        frag_i["charDelay"] = new_values["charDelay"]
                    if dirty["color"]:
                        frag_i["color"] = new_values["color"]
                    if dirty["newLine"]:
                        frag_i["newLine"] = new_values["newLine"]
                self._edit_fragments[i] = frag_i
            batch_count = len(targets)
            index = first
        elif self._values_match_fragment(index, new_values):
            # Nothing actually changed (auto-commit on row switch): no
            # snapshot, no tree rebuild, no preview jump.
            return True
        else:
            self._push_undo_snapshot()
        frag = dict(self._edit_fragments[index])
        frag.update(new_values)
        self._edit_fragments[index] = frag
        self._edit_index = index
        selection_before = self.editor_tree.selection()
        self._populate_editor()
        # Populate collapses the tree selection to _edit_index; restore
        # the user's (possibly multi-row) selection so batch editing
        # doesn't deselect everything after the first commit.
        if inserted_anchor is not None:
            restored = (str(index),)
        else:
            restored = tuple(
                item
                for item in selection_before
                if item.isdigit()
                and 0 <= int(item) < len(self._edit_fragments)
            )
        if restored and self.editor_tree.selection() != restored:
            self.editor_tree.selection_set(restored)
        # Refresh the dirty-baseline to the just-written values so the
        # next batch edit compares against current state (e.g. changing
        # color back to the originally loaded color is still a change).
        self._load_fields_from(index)
        self._refresh_preview_from_edit()
        if jump_preview:
            # Jump the preview to the edited fragment so the change is
            # immediately visible (and audible when preview audio is playing).
            target = min(start, self._preview_duration)
            self.preview_scale_var.set(target)
            self._update_preview()
            if self._preview_audio_playing and self._pygame is not None:
                try:
                    self._pygame.mixer.music.play(start=max(target, 0.0))
                except Exception:
                    pass
            elif self._preview_audio_loaded:
                self._preview_needs_seek = True
        if not silent:
            if batch_count > 1:
                self._log(
                    f"Applied to {batch_count} selected fragments "
                    "(remember Save JSON)."
                )
            else:
                self._log(f"Fragment {index + 1} updated (remember Save JSON).")
        return True

    def _clear_pending_duplicate(self):
        self._pending_duplicate_anchor = None
        button = getattr(self, "apply_button", None)
        if button is not None:
            button.config(text="Apply")

    def _selected_indices(self):
        indices = []
        for item in self.editor_tree.selection():
            try:
                index = int(item)
            except (TypeError, ValueError):
                continue
            if 0 <= index < len(self._edit_fragments):
                indices.append(index)
        if not indices:
            fallback = self._selected_index()
            if fallback is not None and 0 <= fallback < len(self._edit_fragments):
                indices = [fallback]
        return sorted(set(indices))

    def _duplicate_fragment(self):
        """Duplicate the selected fragment(s).

        Single selection: stages a copy for manual Apply (nothing is
        inserted yet; editing fields then switching rows also inserts,
        while switching away untouched cancels). Multiple selection:
        inserts an exact copy after each selected fragment immediately
        and selects the copies.
        """
        indices = self._selected_indices()
        if not indices:
            messagebox.showwarning("Editor", "Select a fragment row first.")
            return
        if len(indices) > 1:
            self._clear_pending_duplicate()
            self._push_undo_snapshot()
            for index in reversed(indices):
                self._edit_fragments.insert(
                    index + 1, dict(self._edit_fragments[index])
                )
            # Each earlier insert shifts later copies down by one.
            copies = [str(i + 1 + k) for k, i in enumerate(indices)]
            self._edit_index = indices[0] + 1
            self._populate_editor()
            self._refresh_preview_from_edit()
            self.editor_tree.selection_set(tuple(copies))
            self.editor_tree.see(copies[0])
            self._load_fields_from(self._edit_index)
            self._log(
                f"Duplicated {len(indices)} fragments (copies selected; "
                "Save JSON to keep)."
            )
            return
        index = indices[0]
        self._pending_duplicate_anchor = index
        self._on_editor_select()
        self.apply_button.config(text="Apply insert")
        self._log(
            f"Duplicate of fragment {index + 1} staged — edit the fields "
            f"(e.g. split the text, nudge +0.1s), then Apply (or switch "
            f"rows) to insert it after row {index + 1}. Switching away "
            "without editing cancels it."
        )

    def _add_fragment(self):
        lyric = self.f_lyric_var.get() or "word "
        start = self._parse_field_float(self.f_start_var.get(), "start time")
        if start is None:
            start = (
                float(self._edit_fragments[-1].get("startTime", 0)) + 0.3
                if self._edit_fragments
                else 0.0
            )
        delay = self._parse_field_float(self.f_delay_var.get(), "char delay")
        if delay is None or delay <= 0:
            delay = 0.07
        base = self._selected_index()
        insert_at = len(self._edit_fragments) if base is None else base + 1
        self._push_undo_snapshot()
        self._edit_fragments.insert(
            insert_at,
            {
                "lyric": lyric,
                "startTime": round(max(start, 0.0), 3),
                "charDelay": round(delay, 4),
                "newLine": bool(self.f_newline_var.get()),
                "color": self.f_color_var.get(),
            },
        )
        self._edit_index = insert_at
        self._populate_editor()
        self._refresh_preview_from_edit()

    def _delete_fragment(self):
        indices = self._selected_indices()
        if not indices:
            messagebox.showwarning("Editor", "Select a fragment row first.")
            return
        self._push_undo_snapshot()
        for index in reversed(indices):
            del self._edit_fragments[index]
        self._edit_index = None
        self._clear_editor_fields()
        self._populate_editor()
        self._refresh_preview_from_edit()
        if len(indices) > 1:
            self._log(
                f"Deleted {len(indices)} fragments (Save JSON to keep)."
            )

    def _sort_fragments(self):
        self._push_undo_snapshot()
        self._edit_fragments.sort(key=lambda f: float(f.get("startTime", 0)))
        self._edit_index = None
        self._populate_editor()
        self._refresh_preview_from_edit()
        self._log("Fragments sorted by start time.")

    def _apply_shift_range(self, start, end, delta):
        self._push_undo_snapshot()
        for frag in self._edit_fragments[start:end]:
            frag["startTime"] = round(
                max(0.0, float(frag.get("startTime", 0)) + delta), 3
            )
        self._populate_editor()
        self._refresh_preview_from_edit()

    def _shift_all_fragments(self):
        if not self._edit_fragments:
            messagebox.showwarning("Editor", "No fragments to shift.")
            return
        delta = self._parse_field_float(self.shift_var.get(), "shift amount")
        if delta is None:
            return
        self._apply_shift_range(0, len(self._edit_fragments), delta)
        self._log(f"Shifted all fragments by {delta:+.2f}s (Save JSON to keep).")

    def _line_start_index(self, index):
        start = index
        while start > 0 and not self._edit_fragments[start].get("newLine", False):
            start -= 1
        return start

    def _shift_from_line(self):
        if not self._edit_fragments:
            messagebox.showwarning("Editor", "No fragments to shift.")
            return
        index = self._selected_index()
        if index is None or not (0 <= index < len(self._edit_fragments)):
            messagebox.showwarning("Editor", "Select a line in the editor first.")
            return
        delta = self._parse_field_float(self.shift_var.get(), "shift amount")
        if delta is None:
            return
        start = self._line_start_index(index)
        self._apply_shift_range(start, len(self._edit_fragments), delta)
        self._log(
            f"Shifted fragments from line at "
            f"{float(self._edit_fragments[start].get('startTime', 0)):.2f}s "
            f"onward by {delta:+.2f}s (Save JSON to keep)."
        )

    def _shift_before_line(self):
        if not self._edit_fragments:
            messagebox.showwarning("Editor", "No fragments to shift.")
            return
        index = self._selected_index()
        if index is None or not (0 <= index < len(self._edit_fragments)):
            messagebox.showwarning("Editor", "Select a line in the editor first.")
            return
        start = self._line_start_index(index)
        if start == 0:
            messagebox.showwarning(
                "Editor", "Selected line is the first line — nothing before it."
            )
            return
        delta = self._parse_field_float(self.shift_var.get(), "shift amount")
        if delta is None:
            return
        self._apply_shift_range(0, start, delta)
        self._log(
            f"Shifted fragments before line at "
            f"{float(self._edit_fragments[start].get('startTime', 0)):.2f}s "
            f"by {delta:+.2f}s (Save JSON to keep)."
        )

    def _set_all_delays(self):
        if not self._edit_fragments:
            messagebox.showwarning("Editor", "No fragments to reset.")
            return
        value = self._parse_field_float(self.all_delay_var.get(), "char delay")
        if value is None:
            return
        clamped = min(max(value, 0.005), 1.0)
        self._push_undo_snapshot()
        for frag in self._edit_fragments:
            frag["charDelay"] = round(clamped, 4)
        self._populate_editor()
        self._refresh_preview_from_edit()
        note = " (clamped to 0.005-1.0s)" if clamped != value else ""
        self._log(
            f"Set all {len(self._edit_fragments)} char delays to "
            f"{clamped:.3f}s{note} (Save JSON to keep)."
        )

    def _editor_audio_path(self):
        if self._preview_audio_path and Path(self._preview_audio_path).is_file():
            return Path(self._preview_audio_path)
        if self._edit_source_path:
            stem = Path(self._edit_source_path).stem
            for path in self.files:
                if path.stem == stem:
                    return path
            for candidate in (
                Path(self._edit_source_path).parent / f"{stem}.mp3",
                PROJECT_ROOT / "assets" / "songs" / f"{stem}.mp3",
            ):
                if candidate.is_file():
                    return candidate
        return None

    def _publish_editor_to_cloud(self):
        if not self._edit_fragments:
            messagebox.showwarning("Cloud library", "No edited fragments to publish.")
            return
        audio = self._editor_audio_path()
        if audio is None:
            messagebox.showwarning(
                "Cloud library",
                "No matching MP3 found for these timings. Add the song "
                "with Add files first, or generate timings from it.",
            )
            return
        library = Path(self.library_var.get().strip())
        if not library.is_dir():
            messagebox.showwarning(
                "Cloud library",
                f"Library folder not found:\n{library}\n\n"
                "Clone kurikosancode/ringo-calculator-library there, or "
                "Browse to it in the Cloud library section, then Publish.",
            )
            return
        self.publish_button.config(state="disabled")
        self._log(
            f"Publishing '{audio.name}' to {library} and pushing to GitHub..."
        )
        threading.Thread(
            target=self._publish_worker,
            args=(library, audio, [dict(f) for f in self._edit_fragments]),
            daemon=True,
        ).start()

    def _publish_worker(self, library, audio, fragments):
        def log(message):
            self._queue.put(("log", message))

        try:
            entry = publish_song(library, audio, fragments)
            log(
                f"Published '{entry['title']}' into {library} "
                "(index.json updated). Committing and pushing..."
            )
            status, branch = _git_publish_library(
                library, f"Publish {entry['id']}"
            )
            if status == "clean":
                message = (
                    f"'{entry['title']}' is already up to date on GitHub "
                    "(no changes to push)."
                )
            else:
                message = (
                    f"Published and pushed '{entry['title']}' "
                    f"({entry['id']}) to GitHub branch '{branch}'."
                )
            self._queue.put(("published", message))
        except Exception as error:
            self._queue.put(
                (
                    "publish_failed",
                    f"Publish failed: {error}\n\n"
                    f"Files may already be copied into:\n{library}\n"
                    "Check git status there.",
                )
            )

    def _scale_all_char_delays(self):
        if not self._edit_fragments:
            messagebox.showwarning("Editor", "No fragments to respeed.")
            return
        speed = self._parse_field_float(self.char_speed_var.get(), "char speed")
        if speed is None:
            return
        if not 0.25 <= speed <= 4.0:
            messagebox.showwarning(
                "Editor", "Char speed must be between 0.25 and 4.00."
            )
            return
        self._push_undo_snapshot()
        count = scale_char_delays(self._edit_fragments, speed)
        self._populate_editor()
        self._refresh_preview_from_edit()
        self._log(
            f"Char speed x{speed:.2f} applied to all {count} char delays "
            "(Save JSON to keep)."
        )

    def _smooth_editor_delays(self):
        if not self._edit_fragments:
            messagebox.showwarning("Editor", "No fragments to smooth.")
            return
        self._push_undo_snapshot()
        delays = [float(f.get("charDelay", 0.07)) for f in self._edit_fragments]
        for frag, delay in zip(self._edit_fragments, _smooth_delays(delays)):
            frag["charDelay"] = round(delay, 4)
        self._populate_editor()
        self._refresh_preview_from_edit()
        self._log("Char delays smoothed across neighboring fragments.")

    def _refresh_preview_from_edit(self):
        self._preview_fragments = self._edit_fragments
        self._preview_duration = _preview_duration(self._edit_fragments)
        self.preview_scale.config(to=max(self._preview_duration, 1.0))
        if float(self.preview_scale_var.get()) > self._preview_duration:
            self.preview_scale_var.set(self._preview_duration)
        self._update_preview()

    def _save_editor_json(self):
        if not self._edit_fragments:
            messagebox.showwarning("Editor", "No fragments to save.")
            return
        path = self._edit_source_path
        if not path:
            path = filedialog.asksaveasfilename(
                title="Save timing JSON",
                initialdir=str(SCRIPT_DIR / "output"),
                initialfile="timings.json",
                defaultextension=".json",
                filetypes=[("Timing JSON", "*.json")],
            )
            if not path:
                return
        try:
            Path(path).write_text(
                json.dumps(self._edit_fragments, ensure_ascii=False, indent=2),
                encoding="utf-8",
            )
        except Exception as error:
            messagebox.showerror("Editor", f"Could not save: {error}")
            return
        self._edit_source_path = path
        self._log(f"Saved {len(self._edit_fragments)} fragments to {path}")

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
        try:
            lead_in = float(self.lead_in_var.get().replace(",", "."))
        except ValueError:
            lead_in = 0.08
            self._log("Lead-in wasn't a number — using 0.08s.")
        opts = {
            "model": self.model_var.get(),
            "device": self.device_var.get(),
            "language": self.language_var.get().strip() or None,
            "lead_in": lead_in,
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
                min_newline_gap=0.8,
                char_delay_min=0.04,
                char_delay_max=0.12,
                lead_in=opts.get("lead_in", 0.0),
            )
            output_dir = Path(opts["output_dir"])
            output_dir.mkdir(parents=True, exist_ok=True)
            published_ids = []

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
                self._queue.put(
                    ("preview", (fragments, str(audio_path), str(out_path)))
                )
                if opts["publish"]:
                    entry = publish_song(
                        Path(opts["library_dir"]), audio_path, fragments, title=title
                    )
                    published_ids.append(entry["id"])
                    log(f"  -> published to cloud library as '{entry['title']}'")
            if published_ids:
                log("Committing and pushing the cloud library...")
                try:
                    status, branch = _git_publish_library(
                        Path(opts["library_dir"]),
                        "Publish: " + ", ".join(published_ids),
                    )
                    if status == "clean":
                        log("Cloud library already up to date on GitHub (nothing new to push).")
                    else:
                        log(f"Cloud library pushed to GitHub branch '{branch}'.")
                except Exception as push_error:
                    log(
                        "Cloud library files were copied, but commit/push "
                        f"failed: {push_error}"
                    )
            self._queue.put(("done", None))
        except Exception:
            self._queue.put(("error", traceback.format_exc()))


if __name__ == "__main__":
    GeneratorApp().mainloop()
