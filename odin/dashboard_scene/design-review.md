# Design Review: `odin/dashboard_scene/design.md`

## Verdict

**APPROVED.**

Independent re-audit of the revised `odin/dashboard_scene/design.md` against pinned `vendor/gekko` (`9881cfef4ce9d3fbd7484b38e3a388792a942560`), `odin/usage_windows`, `tests/ui_boundary.py`, `mise.toml`, `.agents/skills/odin-package-design/SKILL.md`, and the local pinned toolchain confirms that all four blocking defects (`B1`–`B4`) and both major specification/verification gaps (`M1`–`M2`) from the prior review have been resolved without introducing new contradictions.

Implementation may proceed under invariants `I1`–`I5`. Any observable contract change discovered during implementation must reopen review.

---

## Disposition Against Review Criteria

| Area | Disposition | Verification Summary |
|---|---|---|
| Frontend parity & fixture math | **Pass** | Original frontend behavior (`163980da7b7c6e8ac473dd12a56a056b564994a3`) is cleanly distilled; acceptance fixture arithmetic independently verified (`$0.305` / `46` on Mar 30, `$2.0001` / `200` on Mar 31, `$2.3051` / `246` for 7d, `$3.5551` / `266` for 30d; A `$0.3` / `36`, B `$2.0051` / `210` for 7d; Today with A empty). |
| Rendering boundary & Gekko feasibility (`B1`) | **Pass** | Public `gekko/{window,gpu,bridge,ui,text}` draw path verified against actual signatures (`gpu.target_size`, `gpu.color_target`, `bridge.project`, `text.painter_init`, `text.upload`, `text.encode_composite`, `gpu.Clear_Color`, `window.gpu_snapshot(w).settled`, `Hooks.close`). Zero Metal, AppKit, Foundation, or `gekko/metal` imports; passes `tests/ui_boundary.py`. Narrow upstream `surface` gap (`surface.end_attach` non-nil `^Completion` / autorelease pool and bulk readback vs `1×1` `surface.probe`) accurately separated from the unblocked windowless baseline. |
| Geometry, bounds & math (`B2`, `I3`) | **Pass** | Strict integral logical extents with `scale ∈ {1, 2}` and `1 <= pixel_w, pixel_h <= 16384` (max `16384 pt` at 1×, `8192 pt` at 2×) guarantee exact `f32` edges, exact `text.scale_for_target`, and exact agreement between half-open pixel centers `((x+0.5)/s, (y+0.5)/s)` and `metal.edge_to_pixel`. Bar height returns `0` at `H = 0` or `value = 0` and `max(1, floor(H*value/peak)) ∈ [1, H]` otherwise; exact USD cross-product fits 64 decimal digits (well within 256-bit unsigned arithmetic) and token products fit `u128`. Column inset `2 pt` is gated on `W >= 5N`, avoiding underflow. |
| Data validation & conservation (`B3`, `I1`) | **Pass** | Ordered 5-step `replace_source` admission explicitly enforces 30-day UTC midnight `DayTable` (including for replay), contiguous zero-offset coverage even on empty sessions, per-row `validate_sessions` + non-negative cost + strict `agent` UTF-8/control/separator rejection + checked `u64` component sum (including sentinels), single `usage_windows.cost_series(..., .Daily, by_effort=true, by_directory=false)` call, and upfront precomputation + cross-grouping (`days` vs `providers`) check of all `3 × (P + 1)` views, eliminating surprise `.CostOverflow` on filter switches. |
| Ownership, staging & lifetimes (`B4`, `I2`, `I5`) | **Pass** | One stable double-buffered `ui.Window` per `Scene`; `build` is private and synchronous inside atomic `init`/`replace_source`/`set_status`/`dispatch` transactions with all fallible staging before `ui.begin_frame` and `ui.abort_frame` rollback on failure. Reentrancy fails closed as `Busy`. `set_status` error reason is bounded to 1–160 bytes of valid single-line UTF-8 with `"Usage unavailable"` fallback, guaranteeing `text.line_init` cannot fail on bad caller strings. `state` stays `core`-only; private helpers use `@(private)`. |
| Transitions, macOS input & replay (`M1`, `I4`) | **Pass** | macOS modifier stripping (`Function`, `Numeric_Pad`, `Caps_Lock`), nonrepeated `Command+Q` host quit, `Shift-Tab` allowance, repeat filtering, `Enter`/`Move`/`Drag`/`Leave`/`Down`/`Up` semantics (including metric-identity press matching and day-bar click), display-only breakdown rows (`Miss`, outside Tab), detail priority (`hover > pin > cursor on day focus > latest`), blur/restore and `< 320×200` / `Empty` focus rules, deterministic `"[n]"` full-catalog badges, and fixed-point `1/256 pt` scroll quantization with clamp/outward-residue discard are all unambiguous. |
| Verification & delivery gate (`M2`) | **Pass** | Bounded TLC wrapper (depth `0..=4`, non-wrapping generation/revision `0..=4`, discrete presets and small action families) ensures finite exhaustive checking while Rust simulation remains uncapped. All six targeted negative controls mutate only isolated copies under `odin/dashboard_scene/`. Toolchain resolution verified locally (`odin dev-2026-12`, `mise where github:leanprover/lean4` → Lean `4.36.0`, `quint 0.35.0`, `.raven/raven`). Retry log protocol for `.raven/dashboard-scene-check.log` and unique `.raven/dashboard-scene-<unique>/` run directories is fail-closed. |

---

## Non-Blocking Implementation Watch-Items

No design changes are required before coding. Keep these points in mind during implementation:

1. **Font-independent slot consistency for Quint replay**: Because Quint freezes literal control-slot dimensions for the short acceptance-fixture names (`"A"`, `"B"`) and asserts equality against production layout before replay, ensure `dashboard_scene/state` computes deterministic integer slot widths/heights for range and provider buttons while `dashboard_scene` handles badge/ellipsis text fitting strictly inside those slots (wrapping to a new row only when slot geometry dictates).
2. **Oversized `agent` byte lengths**: `text.line_init` enforces `text.MAX_TEXT_BYTES` (`1 << 24`). Any valid UTF-8 `agent` exceeding that limit will fail during `replace_source` staging and preserve the prior snapshot cleanly; ensure the staging failure path maps `.Too_Large` cleanly without leaking staged resources.
3. **Out-of-viewport wheel events**: Keep `state` and Quint identical on whether a finite wheel event whose `(x, y)` lies outside the document viewport (making both axes inapplicable) leaves `hover`/`press` unchanged or clears them.

---

## Missing Evidence (Expected at Design Stage)

* `.raven/dashboard-scene-check.log` and per-stage verification logs do not exist yet (verified by directory inspection); no implementation, Lean proofs, Quint/TLC runs, Odin native/offscreen tests, or negative-control runs have been executed.
* Final completed GPU pixel readback remains explicitly blocked upstream on Gekko (`surface.end_attach` handle-free completion/autorelease-pool wrapper and bulk readback API) and must be reported separately from the mandatory windowless baseline and runnable window example.
