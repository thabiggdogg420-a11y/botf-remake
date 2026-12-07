# verify: one-command export, test and capture

Run after every merge (nothing is scheduled; it only runs when someone runs it):

    powershell -NoProfile -File remaster\tools\verify\verify.ps1

Options: `-Target both|windows|web`, `-SkipExport`, `-SkipTests`, `-SkipCapture`. Exit code 0 only if every step passed.

Output: `remaster\captures\<yyyy-MM-dd>\<HHmmss>\` (gitignored), `captures\latest.txt` holds the last run's path.
- `sheet-<group>.png` contact sheets: `screens` (title, new game, F1-F8 screens), `battles` (five battle situations),
  `galaxy` (galaxy open plus each anomaly type), `compat` (the same anomalies under the Compatibility renderer), `smoke`
  (pc_smoke's screens), `web` (headless-browser capture of the web build). A shot that is one flat colour is marked BLANK.
- `summary.md` / `summary.json`: one row per step. `logs\` holds every process's stdout and stderr.

What runs, and how it overlaps:
1. Import once. Stamp the Windows preset with version `0.1.<commit count>` (restored after export; the exe also gets the icon).
2. Windows export, Web export and 10 headless suites run at once (no GPU). The capture windows start in the same moment:
   four Godot windows (screens, battles, galaxy, compat) and `pc_smoke`, sharing the GPU.
3. `battle-scene` runs alone afterwards: its frame-step check is wall-clock sensitive and fails under load.
4. Web capture (headless Chrome against `serve_web.py`), then contact sheets.
`pc_smoke` shares the GPU with the captures here, so its fps numbers are lower than a solo run; its pass/fail is what counts.

Serving the web build for play: `python remaster\tools\verify\serve_web.py` (binds 127.0.0.1 only, COOP/COEP on, refuses any other
bind address). Never publish it.

One-time setup for the Web export: `powershell -File remaster\tools\verify\setup-web-export.ps1` (installs the `web_*.zip`
templates). Until then the Web step reports BLOCKED. Even after that, the Web export and capture are blocked until the wasm
GDExtension core exists (lane L5): `core\botf_core.gdextension` has no `web` library entry, and `core\bin` holds no wasm build.

Debug env switches in the game (all off unless set, all read-only diagnostics, none in a shipped path):
`ROUND_TIMING` (prints round-start timings), `BOTF_CUE_TRACE` (prints audio cue scheduling), `SHOT_*` (screenshot tool only),
`BOTF_AUDIO_DIR`, `BOTF_HERO_MANIFEST`, `BOTF_RESOLVED_MANIFEST` (asset locations; to become pack-building inputs for the web build).

Browser frame-time tools (25 Nov 2026, the choppy-browser round; each is headed Chrome, window parked off-screen, BelowNormal, muted):
- `perf_frames.py <url or build folder> <out> [--scenario cold|warm|reload] [--cpu 1|4] [--settle-s 20] [--pass-bar]`: title -> New Campaign
  -> galaxy, every presented frame timed (p50/p95/p99, worst, frames over 33 ms) for the title and galaxy, idle and with the mouse
  moving. `--cpu 4` is Chrome's 4x CPU throttle (a mid-range machine). `--pass-bar` exits 1 on a miss; `verify.ps1` runs it as
  `web-frame-bar`. `perf_table.py <dir> [glob]` prints one line per saved pass. A `?build=webgl|webgpu` loader URL picks the renderer.
- `perf_probe.py`: per-phase main-thread callback time, draws / program switches per frame, `--census` (draws per framebuffer and
  program, blocking GL queries), `--ablate` / `--ablate-title` (drop groups of draws and see what the frame costs).
  `--chrome-arg=--disable-gpu-vsync --chrome-arg=--disable-frame-rate-limit` shows the uncapped cost of a frame.
- `perf_cpuprof.py`: DevTools CPU profile of the idle title and galaxy.
Timing taken while another job loads the machine is not clean: note the CPU load and re-measure when quiet.

Click-lag and Graphics toggle tools (7 Dec 2026, the weblag round; headed Chrome, off-screen, always `--mute-audio`):
- `web_lag.py <build folder> <out> [--tag t] [--cpu 1|4] [--settle-s 8] [--glfirst] [--pass-bar]`: drives title -> Quick Start ->
  tutorial -> the F-key tabs -> end turn from `web_lag_flow.json`. Per click it records `first_ms` (click to first changed frame),
  `worst_ms` (longest gap after), `settle_ms` and `blocked_ms`; per phase frame p50/p95/worst; and audio underruns counted by a
  patched AudioWorklet (nothing is played aloud). "Audible" means the ring ran dry within 0.5 s of real signal. `--glfirst` lists the
  slowest GL program links. `--pass-bar` exits 1 on a miss and prints a `BAR:` line; `verify.ps1` runs it as `web-click-bar` at 4x.
  Audio ring: `audio/driver/output_latency.web` in `project.godot` is 400 ms (341 ms ring); the default 4096-sample ring underran on
  every long frame.
- `web_toggle_test.py <layout folder> --expect switch|stay`: Settings > Graphics (browser). `switch` needs a two-build layout
  (loader index.html plus `webgl/` and `webgpu/`) and proves a switch to the other build and back; `stay` needs a flat build and
  proves the row is replaced by the "one build only" caption and nothing is stored.
