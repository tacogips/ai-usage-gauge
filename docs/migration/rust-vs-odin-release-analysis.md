# Rust vs Odin Release Build Analysis (macOS arm64)

Date: 2026-12-23
Commits compared:
- **Rust**: `v0.9.2` / `v0.9.3` (`f306893`, `target/release/*`, `dist/homebrew-cask/work/ai-usage-gauge-0.9.2-darwin-arm64/AIUsageGauge.app`, GitHub Release `v0.9.3`)
- **Odin**: `main` (`67cda35` / `b84fc1d`, `odin build odin/gauge_app/app -o:speed -vet`)

---

## 1. Executive Summary

Migrating `ai-usage-gauge` from Rust (Tokio + GPUI + rusqlite + reqwest/rustls + tray-icon) to Odin + Gekko (direct AppKit + Metal) reduced:

- **Main executable size**: `16.04 MB` → `1.58 MB` unstripped / `1.47 MB` stripped (**-90.8%**, **10.9× smaller**)
- **Total `.app` bundle size**: `25 MB` → `3.3 MB` (**-87%**, **7.6× smaller** — over half of the Odin bundle is `AppIcon.icns` at `1.88 MB`)
- **Menu-bar resident memory (physical footprint)**: `34.9 MB` (peak `63.8 MB`) → `14.3 MB` (peak `14.5 MB`) (**-59% steady**, **-77% peak**)
- **Dashboard open memory (physical footprint)**: `138.7 MB` (GPUI dashboard process alone; `~173.6 MB` combined with resident tray) → `36.8 MB` (single process) (**-73.5%** vs dashboard alone, **-78.8%** vs tray+dashboard combined)
- **Dashboard idle CPU**: `6.4%` (Rust GPUI) / `2.5%–3.3%` (pre-optimization Odin) → `0.0%–0.1%` (**-98% vs Rust**)
- **Threads**: `20` (menu-only) / `23` (dashboard alone, `43` combined) → `5` (menu-only) / `6` (dashboard open) (**-75% to -86%**)
- **Dynamic frameworks/libraries linked**: `22` → `11` (**-50%**)

---

## 2. Binary & Bundle File Size Comparison

### Executables (macOS arm64, release builds)

| Artifact | Rust (`--release`, `lto="thin"`, `strip="symbols"`) | Odin (`-o:speed`) | Delta |
|---|---:|---:|---|
| Main app binary (`ai-usage-gauge-app`) | `16,039,680 B` (`15.3 MiB`) | `1,576,280 B` (`1.50 MiB`) unstripped<br>`1,472,336 B` (`1.40 MiB`) `strip -x` | **-90.2%** unstripped<br>**-90.8%** stripped (**10.9× smaller**) |
| Separate CLI binary (`ai-usage-gauge`) | `8,688,896 B` (`8.29 MiB`) | *Merged into single binary* | **-100%** (no separate binary) |
| Separate GPUI binary (`ai-usage-gauge-ui`) | `11,556,064 B` (`11.02 MiB`) | *Merged into single binary* | **-100%** (no separate binary) |
| Combined executable payload in `.app` | `24,728,576 B` (`23.58 MiB`) | `1,576,280 B` (`1.50 MiB`) | **-93.6%** (**15.7× smaller**) |
| Main binary (`gzip -c`) | `7,096,733 B` (`6.77 MiB`) | `765,894 B` (`0.73 MiB`, stripped) | **-89.2%** (**9.3× smaller**) |

### Mach-O Segment Sizes (`size`)

| Binary | `__TEXT` | `__DATA` |
|---|---:|---:|
| Rust `ai-usage-gauge-app` | `14,041,088 B` (`13.39 MiB`) | `49,152 B` |
| Rust `ai-usage-gauge-ui` | `9,666,560 B` (`9.22 MiB`) | `32,768 B` |
| Rust `ai-usage-gauge` | `7,258,112 B` (`6.92 MiB`) | `32,768 B` |
| Odin `ai-usage-gauge-app` (`-o:speed`) | `1,294,336 B` (`1.23 MiB`) | `114,688 B` |

### Application Bundle & Distribution

| Artifact | Rust (`v0.9.2` / `v0.9.3`) | Odin (`gauge-bundle`) | Notes |
|---|---:|---:|---|
| `.app` bundle on disk (`du -sh`) | `25 MB` (arm64) / `27 MB` (x64) | `3.3 MB` (arm64) | Odin bundle = `1.5 MB` binary + `1.88 MB` `AppIcon.icns` |
| `.dmg` installer (arm64) | `15.0 MB` (`v0.9.3`, `15,007,571 B`) | ~`2.6 MB` est. (`0.73 MB` gzipped bin + `1.88 MB` icon) | ~**83% smaller** download |
| `.dmg` installer (x64) | `16.2 MB` (`v0.9.3`, `16,156,160 B`) | — | — |

### Why the Rust Binary Was ~10× Larger

From `f306893:Cargo.toml`, the Rust release binary statically compiled and monomorphized:
1. **Bundled SQLite (`rusqlite` with `bundled`)** — C SQLite engine linked into both CLI and app.
2. **Async/HTTP/TLS stack** — `tokio` (`features = ["full"]`), `hyper`, `hyper-util`, `reqwest` + `rustls` (TLS + crypto + root certs).
3. **GPUI + `emaki-gpui` + `tiny-skia` + `png`** — full UI framework, layout engine, and software rasterizer.
4. **Timezone & serialization crates** — `chrono-tz` (embedded IANA TZ database), `serde` / `serde_json` (`arbitrary_precision`), `clap`, `portable-pty`.
5. **Multi-binary architecture** — Rust shipped `ai-usage-gauge-app` (tray + embedded GPUI) plus `ai-usage-gauge` (CLI) separately inside `Contents/MacOS/`, duplicating `ai-usage-core`, SQLite, and Tokio.

In contrast, the Odin version uses:
- A single binary combining resident menu bar, native Metal dashboard (via Gekko), and offline query verbs.
- Zero external C/Rust runtime dependencies (no SQLite, no Tokio, no TLS stack, no bundled TZ database — uses macOS `localtime_r` directly).
- Fixed-capacity value structs and explicit arenas instead of heavy generic monomorphization.

---

## 3. Linked System Libraries (`otool -L`)

- **Rust `ai-usage-gauge-app` (22 dynamic libraries)**:
  `AppKit`, `ApplicationServices`, `Carbon`, `CloudKit`, `ColorSync`, `CoreData`, `CoreFoundation`, `CoreGraphics`, `CoreImage`, `CoreServices`, `CoreText`, `CoreVideo`, `Foundation`, `Metal`, `QuartzCore`, `Security`, `ServiceManagement`, `UniformTypeIdentifiers`, `UserNotifications`, `libSystem.B`, `libiconv.2`, `libobjc.A`.
- **Odin `ai-usage-gauge-app` (11 dynamic libraries)**:
  `AppKit`, `CoreFoundation`, `CoreGraphics`, `CoreText`, `Foundation`, `Metal`, `MetalKit`, `QuartzCore`, `ServiceManagement`, `libSystem.B`, `libobjc.A`.

Halving the dynamic library graph cuts dynamic linker (`dyld`) startup overhead and `__DATA_DIRTY` shared-cache pages.

---

## 4. Runtime Resource Comparison (CPU, Memory, Threads)

Measured on macOS arm64 with isolated temporary `HOME` / state directories and synthetic usage logs:

| Scenario | Metric | Rust (`target/release/ai-usage-gauge-app`) | Odin (before opt) | Odin (after opt, `b84fc1d`) |
|---|---|---:|---:|---:|
| **Menu-only idle** (`refresh=60`) | Physical footprint | `34.9 MB` (peak `63.8 MB`) | `14 MB` | **`14.3 MB`** (peak `14.5 MB`) |
| | RSS | `45.8 MB` | `42.3 MB` | **`37.2 MB`** |
| | Threads | `20` | `6` | **`5`** |
| | Idle CPU | `0.0%–0.5%` | `0.0%` | **`0.0%`** |
| | GPU memory (`IOSurface` / `IOAccelerator`) | `0 MB` | `0 MB` | **`0 MB`** |
| **Menu-only + `--rate-limits`** | Physical footprint | — | `22 MB` | **`14 MB`** (-36%) |
| **Dashboard open, idle** (`--ui dashboard`, Retina 2×) | Physical footprint | `138.7 MB` (peak `141.0 MB`, `--dashboard-only`)<br>~`173.6 MB` combined with tray process | `51 MB` | **`36.8 MB`** (**-73.5%** vs Rust dashboard alone, **-78.8%** combined) |
| | `IOSurface` (dirty) | `51.6 MB` (7 surfaces) | — | **`10.7 MB`** (4 surfaces, **-79%**) |
| | `IOAccelerator (graphics)` (dirty) | `8.5 MB` (`10.7 MB` virtual, 49 regions) | — | **`1.6 MB`** (`3.9 MB` virtual, **-81%**) |
| | Threads | `23` (dashboard alone; `43` combined) | `7` | **`6`** (**-74%** / **-86%**) |
| | Idle CPU | `6.4%` (`1.25s` CPU in 5s) | `2.5%–3.3%` | **`0.0%–0.1%`** (**-98%** vs Rust) |

### Memory Breakdown Comparison (`vmmap -summary`, Dashboard Open)

| Region | Rust (`--dashboard-only`) | Odin (`--ui dashboard`, single process) | Delta |
|---|---:|---:|---|
| **Physical footprint** | **`138.7 MB`** (peak `141.0 MB`) | **`36.8 MB`** (peak `87.3 MB`) | **-101.9 MB (-73.5%)** |
| `IOSurface` (dirty) | `51.6 MB` (7 surfaces) | `10.7 MB` (4 surfaces) | **-40.9 MB (-79.3%)** |
| `IOAccelerator (graphics)` (dirty) | `8.5 MB` (49 regions) | `1.6 MB` (28 regions) | **-6.9 MB (-81.2%)** |
| `MALLOC_SMALL` (dirty) | `11.9 MB` | `10.1 MB` | **-1.8 MB (-15.1%)** |
| `CoreAnimation` (dirty) | `48 KB` | `160 KB` | +112 KB |
| **Total dirty memory (`TOTAL`)** | **`85.7 MB`** | **`32.4 MB`** | **-53.3 MB (-62.2%)** |

### Memory Breakdown of Optimized Odin Build (`vmmap -summary`)

1. **Menu-bar resident (`14.3 MB` physical footprint)**:
   - `MALLOC_SMALL`: `6.3 MB` (AppKit / Foundation / CoreText / ObjC runtime + scanner events)
   - `MALLOC_LARGE`: `2.4 MB` dirty (out of `24.4 MB` virtual — unused pages in `Projection`/`Scanner` stay demand-zeroed and do not consume physical RAM)
   - `__DATA` / `__DATA_DIRTY` / `CG image`: `~2.6 MB` (macOS frameworks + status bar bitmaps)
   - `IOSurface` / `IOAccelerator`: **`0 MB`** (zero GPU allocation until a window opens)
2. **Dashboard open (`36.8 MB` physical footprint, `+22.5 MB` over menu-only)**:
   - `IOSurface`: `10.7 MB` — single on-demand Retina 2× (`1920×1440×4 = 11.06 MB`) `CAMetalLayer` drawable + `NSVisualEffectView` blur backing store
   - `IOAccelerator (graphics)`: `1.6 MB` — Metal pipeline states, glyph atlas texture, and vertex buffers
   - `MALLOC_SMALL` delta: `+3.8 MB` — CoreText glyph cache, Metal driver CPU structures, `dashboard_scene`, and Gekko painters
   - Other (`__DATA`, `CoreAnimation`, `MALLOC metadata`): `~+1.5 MB`
   - Closing the dashboard window releases Metal/`IOSurface` resources and returns footprint to `14.3 MB`.

---

## 5. Key Optimizations Included in `b84fc1d`

1. **Adaptive idle pump sleep in `.Live` phase** (`resident_app/app.odin`, `gauge_app/app/main.odin`): sleeps up to `1000 ms` when the window is open and idle (instead of polling at `16 ms` / 62.5 Hz), while AppKit `nextEventMatchingMask` still wakes immediately on any user input. Reduced idle dashboard CPU from `2.5%–3.3%` to `0.0%–0.1%`.
2. **All-`.Reuse` scanner fast path** (`usage_sources/scanner.odin`): moves unchanged `events` directly across commits without re-sorting/allocating and tracks `content_generation`.
3. **Zero-clone worker reuse & sparse projection copy** (`gauge_app/worker.odin`): replaced up-to-16 MiB `capture_pre` deep-clones with `content_generation` checks, replaced 640 KiB full-struct `Projection` `memset`/`memcpy` with active-prefix copies, and reduced worker scratch arena block size from `1 MiB` to `64 KiB`.
4. **On-demand `limits_worker` & proportional JSON parse arena** (`gauge_app/limits.odin`, `gauge_app/app/limits.odin`, `gauge_app/app/main.odin`): avoids spawning/waking `limits_worker` when `--rate-limits` is absent, caches `fstat` metadata on reads, sizes the parse arena proportionally to file size (`64 KiB` floor instead of fixed `8 MiB`), and skips redundant snapshot publication/redraws on unchanged fast-path refreshes.
5. **Tightened settings quad budget** (`resident_app/types.odin`, `resident_app/dashboard.odin`): reduced `settings_painter` capacity from `32,768` to `8,192` quads (`SETTINGS_MAX_QUADS`).
