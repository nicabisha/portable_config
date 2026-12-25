# portable_config

A portable, anime-oriented [mpv](https://mpv.io) configuration for Windows. Everything
lives in one directory tree that you drop next to `mpv.exe` — no external script installs
required: the UI, hover thumbnails, a smart subtitle loader and a video clipping tool are
all bundled.

Developed and tested against recent mpv builds (currently `0.42.0-dev`). Requires
**mpv 0.40.0+** (`--save-watch-history`, added in 0.40.0; native `--autocreate-playlist`
needs 0.39.0+).

## Features

### Playback
- Smooth frame pacing: `video-sync=display-resample` with `d3d11-flip=yes`
- Hardware decoding via `hwdec=auto-safe`, with `deband` always on
- Large demuxer cache (500 MiB) plus `prefetch-playlist` for gapless episode transitions
- Native directory playlists: opening any folder builds a playlist from it
  (`autocreate-playlist=same`), with `directory-filter-types` making sure only media
  files are picked up — thumbnails, `.txt` files and subfolders are ignored
- Playlist sorting (`sort_playlist.lua`): sort playlists by natural filename
  (`name-asc` / `name-desc`) or modification date (`date-desc` / `date-asc`),
  persisted across sessions and applied automatically on file load

### Resume & history
- `save-position-on-quit` resumes every file where you left off
- Files that were watched to the end are **not** saved, so re-opening them starts
  from scratch (see the `[dont-save-at-end]` profile in `mpv.conf`)
- Watch history is logged to a JSONL file and browsable with mpv's built-in
  `select.lua` (`g-h`)

### Anime / subtitles
- Prefers Japanese audio and English subtitles (`alang` / `slang`)
- ASS subs are allowed into the black bars (`sub-ass-force-margins`), plain text subs
  stay inside the frame (`sub-use-margins=no`)
- uosc colors OP/ED chapter ranges on the timeline, matching both Japanese
  (`オープニング` / `エンディング`) and English (`OP` / `ED`) patterns
- **smart_subs**: if a `Subs/` or `Subtitles/` folder contains a subfolder whose name
  matches the playing episode, every `.srt` / `.ass` / `.vtt` inside is loaded —
  recursively — with language hints parsed from filenames (`en`, `ja`, `zh`, `ko`
  tokens) so `slang` picks the right track instead of falling back to file order

### UI
- [uosc](https://github.com/tomasklaen/uosc) with a customized control bar
  (chapters, stream quality, speed slider, shuffle/loop, playlist sort buttons, volume)
- [thumbfast](https://github.com/po5/thumbfast) hover thumbnails on the seekbar
- mpv's own OSD bar and window border are off — uosc draws everything

### Files & screenshots
- Screenshots are saved next to the video, organized per file:
  `<video folder>/screenshots/<video name>/<video name>-HHMMSS-NNNN.png`
  Screenshots of streams (URLs, where the video has no folder) fall back to
  `portable_config/screenshots/`
- GIFs loop forever; other files loop only on demand (`l`)
- The Convert menu has size-capped MP4 presets for uploads: **Discord
  (max 20 MB)** and **4chan (max 4 MB)**. They derive a bitrate budget from
  the cap and the file's duration (downscaling at very tight budgets),
  verify the output size afterwards, and retry at a lower bitrate if the
  encode overshoots. Completion shows the final file size.

### Streams (yt-dlp)
- Stream quality is capped at 1080p: this setup was tuned on a laptop with a
  GTX 1650 Ti, which has no AV1 hardware decoding. Higher-quality YouTube streams
  are frequently AV1/VP9 4K, and software-decoding those stutters — so
  `ytdl-format` selects the best format at or below 1080p instead

### Volume
- One global volume is remembered across sessions (`remember_volume.lua`)
- `volume` and `mute` are excluded from watch-later data, so resuming a file never
  restores some old per-file volume

## Layout

```
portable_config/
├── mpv.conf                  # main configuration
├── input.conf                # custom key bindings
├── script-opts/
│   └── uosc.conf             # customized uosc UI
├── scripts/
│   ├── uosc/                 # vendored UI — github.com/tomasklaen/uosc
│   ├── thumbfast.lua         # vendored thumbnails — github.com/po5/thumbfast
│   ├── sub-cut.lua           # clip fragments — github.com/kelciour/mpv-scripts (modified)
│   ├── smart_subs.lua        # custom: recursive subtitle loader
│   ├── smartrc.lua           # custom: smart right-click behavior
│   ├── remember_volume.lua   # custom: global volume persistence
│   ├── remember_loop.lua     # custom: loop-file state persistence
│   └── sort_playlist.lua     # custom: playlist sorting by name/date
└── fonts/                    # fonts used by uosc

state/                        # runtime state: volume, loop, playlist sort (gitignored)
cache/                        # created at runtime (gitignored)
watch_later/                  # created at runtime (gitignored)
watch_history.jsonl           # created at runtime (gitignored)
screenshots/                  # created at runtime for URL screenshots (gitignored)
```

## Requirements

- Windows
- mpv **0.40.0 or newer** (a recent `master` build is ideal)
- Optional: [yt-dlp](https://github.com/yt-dlp/yt-dlp) on `PATH` for streaming
- Optional: [ffmpeg](https://ffmpeg.org) on `PATH` for `sub-cut.lua`
- Everything else (uosc, thumbfast) is vendored in `scripts/` — nothing else to install

## Installation

Clone (or download) this repo as `portable_config` next to your `mpv.exe`:

```
mpv/
├── mpv.exe
├── mpv.com
└── portable_config/        <- this repo
```

mpv picks up the folder automatically in a portable layout. `cache/` and
`watch_later/` are created on first run and are gitignored, so pulling updates
never touches your playback state.

## Key bindings

Custom bindings — everything else uses mpv defaults:

| Key | Action |
|-----|--------|
| right-click | Play/pause — or, if the file has ended, restart from 0 and keep playing |
| `r` | Restart from 0 and play |
| `l` | Toggle infinite loop for the current file |
| `[` / `]` | Previous / next chapter |
| `Alt+c` | Chapter menu — seek to any chapter, export all (YouTube txt / FFmetadata), or append the current chapter to a txt |
| `Alt+Shift+c` | Cut chapter — pick a chapter, then No subs / Softsub / Hardsub (see sub-cut.lua) |
| `Alt+s` | Cycle playlist sort mode (name/date, asc/desc) |

### sub-cut.lua

Clip fragments of the playing video with ffmpeg (saved next to the source file):

| Key | Action |
|-----|--------|
| `w` / `e` | Set start / end timestamp |
| `ctrl+z` | Cut audio fragment |
| `ctrl+x` | Cut video fragment (soft subtitles) |
| `ctrl+c` | Cut video fragment (hardcoded subtitles) |
| `ctrl+w` / `ctrl+e` | Replay from the start point / replay the last n seconds |
| `ctrl+r` | Reset timestamps |
| `ctrl+shift+s` / `ctrl+shift+h` | Export subtitle track(s) to files (with confirmation) / hardsub the full video |
| `alt+shift+c` | Cut chapter — pick a chapter from a scrolling on-screen menu (15 shown at a time; the top entry is always the current chapter, and the current chapter is also marked `(current)` in the full list), then the cut mode: No subs (x264), Softsub (x264 + embedded text track), or Hardsub (x264 burn-in, veryfast CRF 20 — chosen over NVENC for smaller files at similar speed). Unlike manual cuts (which stream-copy), chapter cuts always re-encode with input seeking, so boundaries are frame-exact even when the chapter mark isn't on a keyframe. Output: `<name>.chNN_<title>[.raw|.softsub|.hardsub]<source ext>`, auto-uniqued — sub-cut always keeps the source file's container (MKV stays MKV, MP4 stays MP4); use convert.lua to change type. Chapter/hardsub re-encodes need an MP4/MKV/MOV source and refuse other containers up front with a pointer to Convert. Also arms `ctrl+w` / `ctrl+e` replay on the chosen chapter |
| Cut button (bottom bar) | Opens the clickable **Cut / clip** menu (uosc): set/replay/reset fragment marks (hints show the current mark times), all fragment cuts, chapter cutting, full-video hardsub and subtitle export. Every item mirrors the keyboard binding above. |

Hardsub modes (`ctrl+c`, `ctrl+shift+h`, chapter Hardsub) burn both kinds of
subtitle track: text-based subs (ASS/SSA/SRT/...) are rendered with libass,
and image-based subs (PGS `.sup`, DVD/VobSub, DVB, XSUB) are composited with
ffmpeg's `overlay` filter. Subtitle cuts (`ctrl+x`, `ctrl+c`, chapter
Softsub/Hardsub) ask which subtitle track to use at export time — the menu
opens on the track you picked last time (or the one currently displayed),
so no pre-selection step is needed. The softsub picker also offers
"All embedded subtitle tracks" (when there are 2+) to mux every eligible
embedded track into the cut at once. Softsub cuts are container-aware:
for MKV output the chosen track transfers untouched (stream copy),
whatever its type — ASS styling preserved; for MP4/MOV output only
text tracks can be muxed (`mov_text`), so image tracks are hidden in
the picker and refused with a pointer to Hardsub. "Extract ALL" copies image tracks out as `.sup`/`.sub`
files. External `.sup`/`.idx` files next to the video are auto-detected too.

All re-encode jobs in sub-cut.lua and convert.lua run silently in the
background (no console window) and show a live percentage in the top-right
corner of the screen. sub-cut encodes write to a `.part` file that is only
renamed to the final name once ffmpeg finishes cleanly, so a leftover
`.part` always means "incomplete" (mpv was closed mid-encode, or it
stalled and was cleaned up after ~30s without progress).

### chapters.lua

Open with `Alt+c` — a popup menu for the current file's chapters. Works for
local files and streams (seeking works wherever mpv has a chapter list; text
exports for streams are written to mpv's working directory).

| Menu entry | Action |
|-----|--------|
| Chapters list | Every chapter with its timestamp — click to seek; the current chapter is highlighted |
| All to `<name>_chapters.txt` | Export all chapters as YouTube-style lines (`0:00 Title`) |
| All to `<name>_chapters.ffmetadata` | Export as FFmetadata; re-inject with `ffmpeg -i in.mkv -i in_chapters.ffmetadata -map_metadata 1 -c copy out.mkv`. Remuxing via convert.lua also carries chapters losslessly |
| Append current chapter to `_chapters.txt` | Append a `timestamp title` line for the chapter you're sitting in, to build a list incrementally |

Both text exports are written next to the source file. Export-all overwrites
the txt, append-current adds to it — so you can export a full list first and
append corrections later. Video cutting lives in sub-cut.lua (`Alt+Shift+c`).

## Configuration notes

A couple of things in `mpv.conf` that are easy to miss:

```ini
# Don't save resume state when a file was watched to the end.
# keep-open/keep-open-pause already pause at the end; this only skips saving.
# profile-restore=copy is required, otherwise save-position-on-quit=no sticks
# for the rest of the session once EOF has been reached.
[dont-save-at-end]
profile-cond=eof_reached
profile-restore=copy
save-position-on-quit=no
```

`keep-open=yes` + `keep-open-pause=yes` pause the player at the end of a file
instead of closing the window; right-clicking (or `r`) then restarts playback
thanks to `smartrc.lua`.

## Credits

- [uosc](https://github.com/tomasklaen/uosc) by tomasklaen — bundled with local
  modifications to `script-opts/uosc.conf`
- [thumbfast](https://github.com/po5/thumbfast) by po5
- [sub-cut.lua](https://github.com/kelciour/mpv-scripts) by kelciour — modified so
  clips are saved next to the played file instead of mpv's working directory
- `smart_subs.lua`, `smartrc.lua`, `remember_volume.lua`, `remember_loop.lua` and `sort_playlist.lua` are custom

Bundled third-party scripts keep their upstream licenses.
