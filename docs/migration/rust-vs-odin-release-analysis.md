# Rust vs Odin Release Build Analysis (macOS arm64)

Date: 2026-12-25 (updated from 2026-12-23 baseline)
Commits compared:
- **Rust**: `v0.9.2` / `v0.9.3` (`f306893`, `target/release/*`, `dist/homebrew-cask/work/ai-usage-gauge-0.9.2-darwin-arm64/AIUsageGauge.app`, GitHub Release `v0.9.3`)
- **Odin (initial opt baseline)**: `main` (`67cda35` / `b84fc1d`, `odin build odin/gauge_app/app -o:speed -vet`)
- **Odin (latest, full Rust parity + popover)**: `main` (`dd43d0f`, `mise run build:gauge-bundle` / `-o:speed`)

---

## 1. Executive Summary

Migrating `ai-usage-gauge` from Rust (Tokio + GPUI + rusqlite + reqwest/rustls + tray-icon) to Odin + Gekko (direct AppKit + Metal) — even after completing full Rust feature parity (multi-select filters, custom model colors, directory labels, view/collapse persistence, async remote SSH status, stay-open translucent Popover, and chart navigation) — reduced:

- **Main executable size**: `16.04 MB` → `2.09 MB` unstripped / `1.95 MB` stripped (**-87.9%**, **8.2× smaller**)
- **Total `.app` bundle size**: `25 MB` → `3.8 MB` (**-84.8%**, **6.6× smaller** — nearly half of the Odin bundle is `AppIcon.icns` at `1.88 MB`)
- **Menu-bar resident memory (physical footprint)**: `34.9 MB` (peak `63.8 MB`) → `19.1 MB` (peak `19.6 MB`) (**-45.3% steady**, **-69.3% peak**; `14.3 MB` prior to stay-open popover panel)
- **Dashboard open memory (physical footprint)**: `138.7 MB` (GPUI dashboard process alone; `~173.6 MB` combined with resident tray) → `40.6 MB` (single process) (**-70.7%** vs dashboard alone, **-76.6%** vs tray+dashboard combined)
- **Dashboard idle CPU**: `6.4%` (Rust GPUI) / `2.5%–3.3%` (pre-optimization Odin) → `0.20%` (`0.010s` in 5s, **-96.9% vs Rust**)
- **Menu-only idle CPU**: `0.0%–0.5%` (Rust) → **`0.00%`** (`0.000s` in 5s)
- **Threads**: `20` (menu-only) / `23` (dashboard alone, `43` combined) → `5` (menu-only) / `6` (dashboard open) (**-75% to -86%**)
- **Dynamic frameworks/libraries linked**: `22` → `12` (**-45.5%**)

---

## 2. Binary & Bundle File Size Comparison

### Executables (macOS arm64, release builds)

| Artifact | Rust (`--release`, `lto="thin"`, `strip="symbols"`) | Odin (`b84fc1d`, `-o:speed`) | Odin (`dd43d0f`, latest `-o:speed`) | Delta (Latest vs Rust) |
|---|---:|---:|---:|---|
| Main app binary (`ai-usage-gauge-app`) | `16,039,680 B` (`15.3 MiB`) | `1,576,280 B` (`1.50 MiB`) unstripped<br>`1,472,336 B` (`1.40 MiB`) `strip -x` | `2,087,760 B` (`1.99 MiB`) unstripped<br>`1,945,840 B` (`1.86 MiB`) `strip -x` | **-87.0%** unstripped<br>**-87.9%** stripped (**8.2× smaller**) |
| Separate CLI binary (`ai-usage-gauge`) | `8,688,896 B` (`8.29 MiB`) | *Merged into single binary* | *Merged into single binary* | **-100%** (no separate binary) |
| Separate GPUI binary (`ai-usage-gauge-ui`) | `11,556,064 B` (`11.02 MiB`) | *Merged into single binary* | *Merged into single binary* | **-100%** (no separate binary) |
| Combined executable payload in `.app` | `24,728,576 B` (`23.58 MiB`) | `1,576,280 B` (`1.50 MiB`) | `2,087,760 B` (`1.99 MiB`) | **-91.6%** (**11.8× smaller**) |
| Main binary (`gzip -c`, stripped) | `7,096,733 B` (`6.77 MiB`) | `765,894 B` (`0.73 MiB`) | `1,027,632 B` (`0.98 MiB`) | **-85.5%** (**6.9× smaller**) |

### Mach-O Segment Sizes (`size -m`)

| Binary | `__TEXT` | `__DATA` |
|---|---:|---:|
| Rust `ai-usage-gauge-app` | `14,041,088 B` (`13.39 MiB`) | `49,152 B` |
| Rust `ai-usage-gauge-ui` | `9,666,560 B` (`9.22 MiB`) | `32,768 B` |
| Rust `ai-usage-gauge` | `7,258,112 B` (`6.92 MiB`) | `32,768 B` |
| Odin `ai-usage-gauge-app` (`b84fc1d`) | `1,294,336 B` (`1.23 MiB`) | `114,688 B` |
| Odin `ai-usage-gauge-app` (`dd43d0f`, latest) | `1,736,704 B` (`1.66 MiB`) | `114,688 B` |

### Application Bundle & Distribution

| Artifact | Rust (`v0.9.2` / `v0.9.3`) | Odin (`b84fc1d`) | Odin (`dd43d0f`, latest) | Notes |
|---|---:|---:|---:|---|
| `.app` bundle on disk (`du -sh`) | `25 MB` (arm64) / `27 MB` (x64) | `3.3 MB` (arm64) | `3.8 MB` (arm64) | Latest bundle = `2.09 MB` binary + `1.88 MB` `AppIcon.icns` (**-84.8%** vs Rust) |
| `.dmg` installer (arm64) | `15.0 MB` (`v0.9.3`, `15,007,571 B`) | ~`2.6 MB` est. | ~`2.9 MB` est. (`0.98 MiB` gzipped bin + `1.88 MB` icon) | ~**81% smaller** download |
| `.dmg` installer (x64) | `16.2 MB` (`v0.9.3`, `16,156,160 B`) | — | — | — |

### Why the Rust Binary Was ~8–10× Larger

From `f306893:Cargo.toml`, the Rust release binary statically compiled and monomorphized:
1. **Bundled SQLite (`rusqlite` with `bundled`)** — C SQLite engine linked into both CLI and app.
2. **Async/HTTP/TLS stack** — `tokio` (`features = ["full"]`), `hyper`, `hyper-util`, `reqwest` + `rustls` (TLS + crypto + root certs).
3. **GPUI + `emaki-gpui` + `tiny-skia` + `png`** — full UI framework, layout engine, and software rasterizer.
4. **Timezone & serialization crates** — `chrono-tz` (embedded IANA TZ database), `serde` / `serde_json` (`arbitrary_precision`), `clap`, `portable-pty`.
5. **Multi-binary architecture** — Rust shipped `ai-usage-gauge-app` (tray + embedded GPUI) plus `ai-usage-gauge` (CLI) separately inside `Contents/MacOS/`, duplicating `ai-usage-core`, SQLite, and Tokio.

In contrast, the Odin version uses:
- A single binary combining resident menu bar (with translucent `NSVisualEffectView` popover), native Metal dashboard (via Gekko), and offline query verbs.
- Zero external C/Rust runtime dependencies (no SQLite, no Tokio, no TLS stack, no bundled TZ database — uses macOS `localtime_r` directly).
- Fixed-capacity value structs and explicit arenas instead of heavy generic monomorphization.

---

## 3. Linked System Libraries (`otool -L`)

- **Rust `ai-usage-gauge-app` (22 dynamic libraries)**:
  `AppKit`, `ApplicationServices`, `Carbon`, `CloudKit`, `ColorSync`, `CoreData`, `CoreFoundation`, `CoreGraphics`, `CoreImage`, `CoreServices`, `CoreText`, `CoreVideo`, `Foundation`, `Metal`, `QuartzCore`, `Security`, `ServiceManagement`, `UniformTypeIdentifiers`, `UserNotifications`, `libSystem.B`, `libiconv.2`, `libobjc.A`.
- **Odin `ai-usage-gauge-app` (`dd43d0f`, 12 dynamic libraries)**:
  `AppKit`, `CoreFoundation`, `CoreGraphics`, `CoreText`, `Foundation`, `Metal`, `MetalKit`, `QuartzCore`, `ServiceManagement`, `libSystem.B`, `libobjc.A`, `libutil` (`libutil` added for PTY/remote SSH status support; `-45.5%` vs Rust).

Halving the dynamic library graph cuts dynamic linker (`dyld`) startup overhead and `__DATA_DIRTY` shared-cache pages.

---

## 4. Runtime Resource Comparison (CPU, Memory, Threads)

Measured on macOS arm64 with isolated temporary `HOME` / `0700` state directories and synthetic usage logs (`--refresh 60`):

| Scenario | Metric | Rust (`target/release/ai-usage-gauge-app`) | Odin (`b84fc1d`) | Odin (`dd43d0f`, latest) |
|---|---|---:|---:|---:|
| **Menu-only idle** (`--refresh 60`) | Physical footprint | `34.9 MB` (peak `63.8 MB`) | `14.3 MB` (peak `14.5 MB`) | **`19.1 MB`** (peak `19.6 MB`, **-45.3% steady / -69.3% peak**) |
| | RSS | `45.8 MB` | `37.2 MB` | `57.1 MB` (`58,448 KB`) |
| | Threads | `20` | `5` | **`5`** (**-75%**) |
| | Idle CPU (5s window) | `0.0%–0.5%` | `0.0%` | **`0.00%`** (`0.000s` in 5s) |
| | GPU memory (`IOSurface` / `IOAccelerator`) | `0 MB` | `0 MB` | **`0 MB`** `IOSurface` / `16 KB` `IOAccelerator` |
| **Dashboard open, idle** (`--ui dashboard`, Retina 2×) | Physical footprint | `138.7 MB` (peak `141.0 MB`, `--dashboard-only`)<br>~`173.6 MB` combined with tray process | `36.8 MB` (peak `87.3 MB`) | **`40.6 MB`** (peak `91.3 MB`, **-70.7%** vs Rust dashboard alone, **-76.6%** combined) |
| | `IOSurface` (dirty) | `51.6 MB` (7 surfaces) | `10.7 MB` (4 surfaces) | **`10.7 MB`** (9 regions, **-79.3%**) |
| | `IOAccelerator (graphics)` (dirty) | `8.5 MB` (`10.7 MB` virtual, 49 regions) | `1.6 MB` (`3.9 MB` virtual) | **`1.6 MB`** (`3.9 MB` virtual, 28 regions, **-81.2%**) |
| | Threads | `23` (dashboard alone; `43` combined) | `6` | **`6`** (**-74%** / **-86%**) |
| | Idle CPU (5s window) | `6.4%` (`1.25s` CPU in 5s) | `0.0%–0.1%` | **`0.20%`** (`0.010s` in 5s, **-96.9% vs Rust**) |

### Memory Breakdown Comparison (`vmmap -summary`, Dashboard Open)

| Region | Rust (`--dashboard-only`) | Odin (`b84fc1d`) | Odin (`dd43d0f`, latest single process) | Delta (Latest vs Rust) |
|---|---:|---:|---:|---|
| **Physical footprint** | **`138.7 MB`** (peak `141.0 MB`) | `36.8 MB` (peak `87.3 MB`) | **`40.6 MB`** (peak `91.3 MB`) | **-98.1 MB (-70.7%)** |
| `IOSurface` (dirty) | `51.6 MB` (7 surfaces) | `10.7 MB` (4 surfaces) | **`10.7 MB`** (9 regions) | **-40.9 MB (-79.3%)** |
| `IOAccelerator (graphics)` (dirty) | `8.5 MB` (49 regions) | `1.6 MB` (28 regions) | **`1.6 MB`** (28 regions) | **-6.9 MB (-81.2%)** |
| `MALLOC_SMALL` (dirty) | `11.9 MB` | `10.1 MB` | `12.0 MB` | +0.1 MB (+0.8%) |
| `MALLOC_LARGE` (dirty) | — | — | `2.5 MB` (`33.6 MB` virtual) | Demand-zeroed arenas |
| `CoreAnimation` (dirty) | `48 KB` | `160 KB` | `928 KB` | +880 KB (popover + glass layers) |
| **Total dirty memory (`TOTAL`)** | **`85.7 MB`** | `32.4 MB` | **`37.6 MB`** | **-48.1 MB (-56.1%)** |

### Memory Breakdown of Latest Odin Build (`dd43d0f`, `vmmap -summary`)

1. **Menu-bar resident (`19.1 MB` physical footprint, `+4.8 MB` vs `b84fc1d` due to stay-open `NSVisualEffectView` popover & Rust-parity feature state)**:
   - `MALLOC_SMALL`: `8.1 MB` (AppKit / Foundation / CoreText / ObjC runtime + popover views + scanner events)
   - `MALLOC_LARGE`: `2.4 MB` dirty (out of `24.4 MB` virtual — unused pages in `Projection`/`Scanner` stay demand-zeroed and do not consume physical RAM)
   - `CoreAnimation`: `784 KB` dirty (popover backing layer)
   - `__DATA` / `__DATA_DIRTY`: `~1.9 MB` dirty (macOS frameworks + status bar bitmaps)
   - `IOSurface`: **`0 MB`** (zero GPU surface allocation until a window opens)
2. **Dashboard open (`40.6 MB` physical footprint, `+21.5 MB` over menu-only)**:
   - `IOSurface`: `10.7 MB` — on-demand Retina 2× `CAMetalLayer` drawable + `NSVisualEffectView` blur backing store
   - `IOAccelerator (graphics)`: `1.6 MB` — Metal pipeline states, glyph atlas texture, and vertex buffers
   - `MALLOC_SMALL` delta: `+3.9 MB` — CoreText glyph cache, Metal driver CPU structures, `dashboard_scene`, and Gekko painters
   - `MALLOC_LARGE`: `2.5 MB` dirty (`33.6 MB` virtual)
   - Closing the dashboard window releases Metal/`IOSurface` resources and returns footprint to menu-only levels.

---

## 5. Key Optimizations Retained & Added Through `dd43d0f`

1. **Adaptive idle pump sleep in `.Live` phase** (`resident_app/app.odin`, `gauge_app/app/main.odin`): sleeps up to `1000 ms` when the window is open and idle (instead of polling at `16 ms` / 62.5 Hz), while AppKit `nextEventMatchingMask` still wakes immediately on any user input.
2. **All-`.Reuse` scanner fast path** (`usage_sources/scanner.odin`): moves unchanged `events` directly across commits without re-sorting/allocating and tracks `content_generation`.
3. **Zero-clone worker reuse & sparse projection copy** (`gauge_app/worker.odin`): replaced up-to-16 MiB `capture_pre` deep-clones with `content_generation` checks, replaced 640 KiB full-struct `Projection` `memset`/`memcpy` with active-prefix copies, and reduced worker scratch arena block size from `1 MiB` to `64 KiB`.
4. **On-demand `limits_worker` & proportional JSON parse arena** (`gauge_app/limits.odin`, `gauge_app/app/limits.odin`, `gauge_app/app/main.odin`): avoids spawning/waking `limits_worker` when `--rate-limits` is absent, caches `fstat` metadata on reads, sizes the parse arena proportionally to file size (`64 KiB` floor instead of fixed `8 MiB`), and skips redundant snapshot publication/redraws on unchanged fast-path refreshes.
5. **Tightened settings quad budget & compact visible-provider layout** (`resident_app/types.odin`, `dashboard_scene/state/reducer.odin`): reduced `settings_painter` capacity from `32,768` to `8,192` quads (`SETTINGS_MAX_QUADS`) and compacted hidden zero-usage provider rows in resident mode.
