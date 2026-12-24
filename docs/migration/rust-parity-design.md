# Rust parity design: remaining user-facing features

Reference: Rust `163980da7b7c6e8ac473dd12a56a056b564994a3`. Baseline: Odin
`b6f3c8e` (feature commit `138bbe6`). Findings below come from reading the
code; none has been reproduced by a failing test yet. Write that test first.

## Scope and decisions

| # | Feature | Decision |
|---|---|---|
| 1 | Model colors | `<state_dir>/chart-colors-v1.json`, resolved once per catalog, consumed only through `b_swatch` |
| 2 | Directory names | `<state_dir>/directory-names-v1.json`, applied when cells are packed, **not** when directories are interned |
| 3 | Selected provider, panel collapse | New record `dashboard-view-v1`; `dashboard-filters-v1` stays byte-identical |
| 4 | Date range or machine status | Machine status. Custom dates are deferred |
| 5 | Audit of `138bbe6` | 20 findings; A1 to A6 are wrong totals or misleading UI |

Custom dates are deferred because the 30-day window (`DAYS`, `REQUIRED_DAYS`,
the day table and the models) is fixed throughout, and Previous/Next already
reach older periods. Remote sync, by contrast, currently hides every failure.

Features 1 and 2 are edited as files, like `machines-v1.json`. There is no
in-app editor in this increment.

### Constraints for every step

- `MAX_CELLS == MAX_SESSIONS == 1024`; `MAX_SUBDAY_CELLS == 2048`.
- Nothing under `odin/`, comments included, may contain a token rejected by
  `tests/ui_boundary.py`.
- `usage-cache-v2.bin` keeps its format and version.
- Do not edit `odin/resident_app/neon_contract_test.odin` or
  `odin/resident_app/settings_test.odin`. Put new resident tests in new files.
- New `Source_Input`, `Config`, `State`, `Settings_Panel` and layout inputs are
  zero-default, and zero means today's behavior. Existing callers, traces and
  frozen layout literals do not change.
- Every new allocation has one owner, a rollback on failure and a cleanup that
  passes `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.

### Shared JSON reader

New file `odin/gauge_app/app/overrides.odin` (`#+build darwin`):

```odin
OVERRIDE_MAX_BYTES :: 64 * 1024
Override_Stamp  :: struct { dev, ino: u64, size, mtime_sec, mtime_nsec: i64 }
Override_Status :: enum u8 { Missing, Unchanged, Loaded, Invalid }

read_override :: proc(state_dir, file: string, last: ^Override_Stamp, a: mem.Allocator) -> (data: []u8, st: Override_Status)
```

Open with `NOFOLLOW|NONBLOCK|CLOEXEC`, then `fstat`. Require a regular file
owned by the effective user, at most `OVERRIDE_MAX_BYTES`. Mode 0644 is fine
because users edit these files. Read only when the stamp changes. The caller
owns `data`, which is non-nil only for `Loaded`.

Both consumers follow the same rules:

- Missing file: empty table.
- Invalid file: reject it whole, keep the last good table, and log one line to
  stderr per stamp. Never log keys or values.
- Parse with a temporary arena, validate everything, build the new owned
  table, then swap and destroy the old one. Allocation failure keeps the old
  table. No partial table is visible.

## 1. Custom model colors

### File format

Same shape as Rust `chartColors`, so users can paste the existing object:

```json
{"dark": {"models": {"claude-opus-4-6": "#ff3366"}, "machines": {"local": "#33ccff"}}}
```

If `light` or `dark` exists, use `dark` (the resident UI is dark only);
otherwise read top-level `models` and `machines`. Validate `light` too. As in
Rust, a key is 1 to 256 bytes without control bytes and a value is `#RRGGBB`.
Cap each map at 256 entries.

### API changes

`odin/dashboard_scene/source.odin`:

```odin
Color_Rule    :: struct { key: string, color: Color }
Series_Colors :: struct { models, machines: []Color_Rule } // borrowed

Source_Input.colors:        Series_Colors
Source_Data.catalog_colors: []Color // parallel to catalog; alpha 0 = no override
```

- `source_build` allocates `catalog_colors` with `allocator` and resolves by
  exact catalog key: `.Models` uses `models`, `.Machines` uses `machines`,
  other groupings have none. `source_destroy` frees it.
- `odin/dashboard_scene/build.odin`: `b_swatch` returns
  `b.src.catalog_colors[j]` when `j` is in range and alpha is nonzero,
  otherwise the current palette. All seven call sites already pass a catalog
  index, so sidebar, daily and subday stacks, selected-provider bars,
  breakdown and tooltip agree without further edits.
- Convert hex as `component / 255`, matching the existing literals, alpha 1.

`odin/gauge_app/app/main.odin`:

- Load `Ctx.colors` before `restore_and_seed`. Check the stamp after the block
  that consumes a worker completion, so setting `publish_pending` there cannot
  be cleared by that turn's `skip_publish`.

### Ownership

Two helpers in `overrides.odin` cover both owners:

```odin
colors_clone   :: proc(src: ds.Series_Colors, a: mem.Allocator) -> (dst: ds.Series_Colors, ok: bool)
colors_destroy :: proc(c: ^ds.Series_Colors, a: mem.Allocator) // idempotent, zeroes c
```

- `colors_clone` copies both slices **and every key string**. A shallow slice
  copy would leave key pointers into a table that the next reload frees. On
  failure it frees what it made and returns zero.
- `Ctx.colors` owns the current table. `run_session` defers `colors_destroy`.
- `Bank.colors` owns a separate clone, because the resident borrows snapshot
  data after publication. `fill_ready` clones **before** its other
  allocations and stores the result in the bank at once, so `bank_free`
  reclaims it on every later failure. Then
  `snap.source.colors = b.colors`.

Rust also colors `model (effort)` series. Odin's Efforts grouping has no model
in its key, so no equivalent applies.

### Admission (`odin/resident_app/admit.odin`)

`admit_source` checks borrowed input before any element is read. Add, in the
`.Ready` branch and before `source_build`, for all new or missing fields:

| Field | Check | On failure |
|---|---|---|
| `colors.models`, `colors.machines` | `slice_ok` with at most 256 entries; each key `string_ok`, 1 to 256 bytes; each component finite and in 0 to 1 | `Invalid_Snapshot` |
| `status_note` (section 4) | `string_ok` at most 160 bytes, then `ds.single_line_ok(note, true)` | `Invalid_Snapshot` |
| `subday_sessions` (missing today) | `slice_ok` with at most `MAX_SUBDAY_SESSIONS :: 2048`; the same field checks as `sessions` | `Invalid_Snapshot` |

Share one per-row check between `sessions` and `subday_sessions`.

### Invariants

- C1: For a catalog index `j`, every surface shows the same color.
- C2: Colors that pass the bounds above never affect admission, totals, catalog
  order or layout. The parser cannot produce colors that fail them.
- C3: No file, or no matching key, renders exactly as today.
- C4: No bank or scene points into `Ctx.colors`.

### Tests

| File | Test | Checks |
|---|---|---|
| `odin/gauge_app/app/overrides_test.odin` (new) | `chart_colors_parse_shapes` | dark, flat, light-only, empty |
| same | `chart_colors_reject_invalid` | short hex, no `#`, control byte, 257-byte key, 257 entries, wrong JSON type, duplicate key |
| same | `override_file_keeps_last_good` | valid, then broken, then missing; symlink rejected |
| same | `colors_clone_rolls_back` | fail each allocation in turn; no leak, zero result |
| same | `bank_colors_survive_reload` | fill a bank, reload `Ctx.colors`, read the bank's keys, free both |
| `odin/dashboard_scene/colors_test.odin` (new) | `model_override_hits_every_surface` | sidebar, stack, breakdown and tooltip fills |
| same | `override_scoped_to_grouping` | a model rule has no effect under Agents |
| same | `no_rules_is_identical` | command list equals the baseline |
| `odin/resident_app/admit_overrides_test.odin` (new) | `admit_rejects_bad_borrowed_fields` | over-long slices, nonzero length with nil data, long key, non-finite color, long or multi-line note, bad subday row |

## 2. Directory display names

### Why not at intern time

`intern_dir` output is persisted in `usage-cache-v2.bin`, and today
`dir_cache_load` passes stored names through `shorten_directory` again.
Interning a friendly name would need a cache clear for each edit and would
turn `A/B/C` into `B/C` on reload. Interned names therefore stay raw, and
labels are resolved where `dir_cache_worker_scan` packs cells.

### File format

```json
{
  "names": {"/Users/me/work/api": "API"},
  "machines": {"buildbox": {"/srv/api": "API (build)"}}
}
```

`machines` is keyed by machine id, as in Rust. A scope must pass
`safe_machine_token` or be exactly `local`, which that check rejects but which
means this Mac here. A machine entry wins over `names`.

- Pass each key through `shorten_directory` before matching, because the cache
  holds only the last two path segments. Full paths and `work/api` both work.
  A key whose shortened form is empty makes the file invalid: id 0 means "no
  directory" and must never be labeled.
- A name is trimmed, 1 to 200 characters, at most `IDENTITY_DIR_BYTES`, valid
  UTF-8 and free of controls (`ds.single_line_ok` rules). A blank name means
  no override and is skipped before the next rule. Reject `(unknown)`, which
  the scene reserves.
- If two keys in one scope shorten to the same text with different names, use
  neither. Record the shortened key in an `ambiguous` set and skip every later
  key found there. Only deleting the pair would let a third colliding key back
  in. The set lives in the parse arena.
- At most 512 entries in total.

### API changes (`odin/gauge_app/app/dir_cache.odin`)

```odin
Dir_Label_Key :: struct { machine: string, dir: string } // machine "" = all
Dir_Labels    :: struct {
	stamp:  Override_Stamp,
	ready:  bool,                     // arena is initialized
	arena:  mem.Dynamic_Arena,        // owns every string
	by_key: map[Dir_Label_Key]string, // backed by dc.allocator, never the arena
}

Dir_Cache.labels: Dir_Labels // worker thread only
dir_labels_destroy :: proc(l: ^Dir_Labels, a: mem.Allocator)
dir_label :: proc(dc: ^Dir_Cache, machine_id: string, dir_id: u16) -> string
```

- A map keeps a pointer to its allocator, and this struct is swapped by value,
  so `by_key` must not use the arena's allocator. `dir_labels_destroy` deletes
  the map, then destroys the arena if `ready`.
- `dir_cache_destroy` calls `dir_labels_destroy`. Clear Cache does not: labels
  are not cache data.
- Refresh the table at the start of each scan. An edit appears on the next
  refresh without rescanning logs and without setting `dc.dirty`.
- Aggregation, folding and sorting continue to use `dir_id`. Only the string
  packed for a cell comes from `dir_label`. Id 0 stays absent.

### Machine identity

`machine_idx` and `Walk_File.machine` currently use the display name, so two
machines with one name merge and would receive each other's labels. Key both by
`rm.id`. Keep two parallel arrays, `machine_ids` for lookup and
`machine_names` for display; index 0 is `local` in both. Cells pack the display
name, so machines sharing a name still appear as one row under Machines, but
their directories are labeled correctly.

Two directories given one name appear as one row; their totals add. Two real
paths sharing their last two segments are already merged today. Separating
them needs full paths in a v3 cache and is out of scope.

### Invariants and tests

- D1: Labels change no token count or cost. They change the cell count only if
  longer strings raise the fold level (section 5).
- D2: Cache bytes are the same with and without labels.

Add to `odin/gauge_app/app/dir_cache_test.odin`:

- `dir_label_applies_without_cache_clear`: scan, write names, scan; same
  totals, new label, `!dc.dirty`.
- `dir_label_machine_scope_wins`, including the `local` scope.
- `dir_label_ambiguous_dropped`: two, then three colliding keys, in every
  order. Three keys where two names agree are still ambiguous.
- `dir_label_empty_key_rejected`: the last good table stays.
- `dir_label_same_machine_name`: two ids, one display name, different labels.
- `dir_label_with_slashes_survives_reload`: label `A/B/C`, fresh `Dir_Cache`.
- `dir_label_shared_name_conserves_totals`.
- `dir_labels_reload_and_destroy`: reload twice, destroy; no leak.

## 3. Selected provider and panel collapse

### Record `dashboard-view-v1`

A second file keeps the v1 filter codec, its proofs and downgrades intact.

| Offset | Size | Field |
|---|---|---|
| 0 | 1 | version = 1 |
| 1 | 1 | grouping, `< 5` |
| 2 | 1 | collapsed mask, `< 16`: bit 0 Overview, 1 Subscription, 2 Charts, 3 Detail |
| 3 | 2 | key length `n`, little-endian, `<= 256` |
| 5 | n | selected catalog key; `n == 0` means All |

File size must equal `5 + n`; the key must pass `ds.single_line_ok`. Use the
same open checks as `read_filter` and write with `write_setting`.

The wire mask is not the in-memory set. `po.Panel.None` is 0, so in
`bit_set[po.Panel; u8]` Overview is bit 1. Encode and decode with an explicit
switch per panel, as `po.encode` does; never transmute. `valid_view` rejects
any member outside `po.ALL_PANELS`, including `.None`.

### Restore when the two files disagree

The files are not written atomically together. If only one write of a grouping
change succeeds, `view.grouping != filter.grouping` on disk. Restore both, then
normalize before anything uses them:

```odin
// order.odin: pure
normalize_view :: proc(v: ra.View_State, grouping: ds.Grouping) -> ra.View_State
// if v.grouping != grouping: key and key_len become zero, grouping = grouping.
// collapsed is always preserved.
```

- `run_session` calls it with the grouping from `read_filter`, which is already
  defaulted when that file is missing or damaged. The result goes to
  `Config.initial_view`.
- `Ctx.last_view` keeps the **raw** disk value, so the first `sync_view`
  rewrites a mismatched record. Otherwise a stale pair would return if the
  user later went back to the old grouping and that view write failed.

Without this, a later collapse would also save the stale pair again.

### API changes

`odin/resident_app/types.odin`:

```odin
View_State :: struct {
	valid:     bool,
	grouping:  ds.Grouping,
	collapsed: bit_set[po.Panel; u8],
	key_len:   u16,
	key:       [MAX_FIELD_BYTES]u8, // bytes past key_len are zero, so == is exact
}
View.view_state: View_State
Config.initial_view: View_State
```

`odin/gauge_app/app/order.odin`: `default_view`, `valid_view`, `encode_view`,
`decode_view`, `read_view`, `save_view` and `sync_view`, parallel to the filter
functions. Add `Ctx.last_view`, and call `sync_view` beside `sync_filter` in
`app_next`.

`odin/dashboard_scene/scene.odin`:

```odin
select_provider :: proc(s: ^Scene, key: string) -> (found: bool, err: Error)
toggle_panel    :: proc(s: ^Scene, p: po.Panel) -> Error // same commit pattern as toggle_sidebar
```

### Applying it to a window

- `prepare_attempt` sets `a.sc.st.collapsed` from `Scope.view_state` next to
  `a.sc.st.order`, before `apply_content`. Four `toggle_panel` calls would
  build four discarded frames.
- `restore_attempt_filters` returns early today when `filter_state` is
  invalid. Split it: the filter part keeps that check and `filter_applied`;
  the provider part has its own `view_state.valid` check and `view_applied`
  flag. Either record can then be restored without the other.

### Selection rules

The saved key changes only on user action. Data can remove a provider from the
catalog, for example after paging to an old period, and that must not erase
the choice.

1. In `h_pointer` and `h_key`, compare `state.provider` before and after the
   input. On change, store the new key, or empty for All.
2. Activating All stores All even if All was already showing. This clears a
   saved key that is currently missing. Focus after the event does not prove
   activation, because a background click keeps focus. Before dispatch,
   record one of:
   - Pointer `.Up`: `press.valid`, `press.target == {.Provider, 0}`,
     `press.generation == generation`, and `ds.pick` at the release point
     returns the same target.
   - Key: `dst.key_action(...) == .Activate` with focus `{.Provider, 0}`.

   Apply the rule only if the dispatch then succeeds without a reject.
3. A grouping change by the user stores the new grouping and an empty key, after
   `drain_group` has applied it.
4. The provider part of `restore_attempt_filters` calls `select_provider` once
   per window, on the first Ready content. If the key is missing, show All and
   keep the saved key. Do not retry later in that window; a sudden filter would
   be confusing.
5. While an automatic fallback shows Agents instead of the user's grouping
   (A10), rules 1, 2 and 4 do nothing. The visible catalog does not belong to
   the saved grouping.

`view_of` must not derive the key from the scene. It copies
`Scope.view_state`, which these handlers own.

### Collapse behavior

- `State.collapsed` in `state/reducer.odin`, a trailing `collapsed := {}`
  parameter on `layout_compute` and `layout_cached`, and a `Layout_Key` field.
  Pass it from every resident caller: `max_offsets`, `reveal`, `panel_at`,
  `plot_day`, `plot_subday`, `toolbar_hit` and `build_frame`.
- In `place`, a collapsed panel returns height 58, giving a 42-point section:
  exactly the existing drag header. Dragging and pairing still work.
- Collapsed Charts keeps its plot x and **width** but sets plot height to 0.
  Horizontal scroll arithmetic stays valid and no point can hit the plot.
  Collapsed Detail sets `detail.h` to 0.
- `history_on` also requires `.Charts not_in s.collapsed`. That one condition
  disables the Tab stop, chart drag, wheel panning, Day targets and the arrow,
  Home and End keys together. Do not add separate checks.
- `build_frame` skips the bodies: cards, subscription items, both charts and
  tooltip, detail and breakdown. For collapsed Charts, `compose_sidebar` draws
  one strip instead of two chart panels. Collapsed strips need the titles
  `Charts` and `Details`.
- `toggle_panel` clears focus, hover, press, drag and chart capture, then
  clamps scroll.
- `.Source` and `.Status` events preserve `collapsed`, as they do `order`.

### Collapse button

One function in `state/layout.odin` supplies the rectangle to painting, hit
testing and drag exclusion:

```odin
collapse_slot :: proc(section: Rect_I) -> Rect_I { return {section.x+section.w-64, section.y+8, 26, 26} }
```

- `panel_hit` with `down = true` returns `.None` inside `collapse_slot`. Both
  `panel_at` and `panel_header_at` use it, so an activating click on the button
  of an inactive window is swallowed, like every other toolbar button, and
  cannot start a drag. The next click collapses the panel. Drop targeting
  (`down = false`) is unchanged.
- Add `Collapse_Overview`, `Collapse_Subscription`, `Collapse_Charts` and
  `Collapse_Detail` to `Toolbar`. `toolbar_hit` tests them against the real
  layout, with subscriptions, order, empty mode and collapse, and only for
  visible sections. They stay available when the sidebar is folded.
- `h_pointer` handles them locally, like `Sidebar_Toggle`: call `toggle_panel`,
  then update `Scope.view_state.collapsed`. Update the exhaustive `Toolbar`
  switches in `toolbar_slot`, `h_pointer` and `app_next`.
- Draw the buttons after all panel bodies. The Detail card starts 16 points
  below its section top and would otherwise tint its button.

Header text must end 8 points before the button, at `r.x + r.w - 72`, where `r`
is the section:

| Text | New width |
|---|---|
| `Overview`, `Subscription Usage` (start at `r.x+16`) | `r.w - 88` |
| `compose_empty` in the sidebar layout (starts at `r.x+124`) | `r.w - 196` |
| Title of chart 0, daily and subday (starts at `r.x+16`) | `r.w - 88` |
| First line of `compose_detail` (starts at `r.x+28`) | `r.w - 100` |

Chart 1 and the other Detail lines are below the button. The non-resident
layout keeps its current widths.

### Lean and Quint

Extend `odin/gauge_app/proofs/FilterPrefs.lean`; leave existing theorems
unchanged. Add `ViewPrefs` with key bytes as `List Nat`, and prove:

- `view_encode_decode_roundtrip` for valid values.
- `view_decode_valid` and `view_restore_always_valid`.
- `view_decode_rejects_bad_length`, `_bad_version`, `_bad_grouping`,
  `_bad_mask`.
- `normalize_scopes_key`: after `normalize`, the groupings are equal, and a
  nonempty key implies they were equal before.
- `normalize_keeps_collapsed` and `normalize_idempotent`.

Text validity is an Odin check covered by tests, not by Lean.

Extend `odin/gauge_app/filter_prefs.qnt` with `viewLive`, `viewDisk`,
`viewDiskPresent`, `viewDiskCorrupt`, `catalog` and `selected` (keys abstracted
to `0..3`, 0 = All).

- `init` chooses the view record independently of the filter record, so
  disagreeing files are initial states.
- `init` and `restartApp` compute
  `viewLive = normalizeView(restoredView, restoredFilter.grouping)`.
- `setGrouping` draws two independent booleans, `okFilter` and `okView`. Each
  disk record changes only if its own write succeeds.
- `openWindow` selects the saved key if the catalog contains it, otherwise 0.
- Add `pressProvider`, `togglePanel` and `replaceSource`. The first two save
  nondeterministically as in `applyEdit`.

Keep the current invariants and add these to `inv`:

- `inv_selected_exists`: `selected == 0 or catalog.contains(selected)`
- `inv_key_scope`: `viewLive.key != 0 implies viewLive.grouping == live.grouping`
- `inv_selected_is_saved`: `selected != 0 implies selected == viewLive.key`

`replaceSource` may set `selected` to 0 but never changes `viewLive.key`.

Directed runs:

- `partialGroupingSaveRun`: `okFilter` without `okView`, then the reverse. Each
  is followed by `restartApp` and ends with an empty key and the same
  `collapsed`.
- `missingKeyKeptRun`: `replaceSource` removes the selected key; the saved key
  stays.

Confirm that two mutants fail: one without `normalizeView`, and one where
`replaceSource` clears the key.

### Tests

| File | Test |
|---|---|
| `odin/gauge_app/app/view_prefs_test.odin` (new) | `view_prefs_roundtrip` (all groupings and masks; key lengths 0, 1, 256), `view_prefs_rejects_malformed` (truncated, trailing byte, 257, control byte), `view_prefs_wire_mask` (each panel's exact bit; `.None` rejected), `view_prefs_disk_save_and_restore`, `view_prefs_mismatch_normalized` (key cleared, collapse kept, disk healed by the first sync) |
| `odin/dashboard_scene/collapse_test.odin` (new) | each panel alone, all four, paired rows, 320-point width, no plot hit when collapsed, scroll clamped, press on the button starts no drag while active or inactive, press beside it still drags, Tab, wheel, drag and arrows ignore collapsed charts, no header text crosses the button in Normal or Empty mode |
| `odin/resident_app/view_state_test.odin` (new) | restore on reopen, view restored when only it is valid, missing key shows All but stays saved, All press clears a missing key, background click with All focused does not, release off All does not, fallback to Agents changes nothing |

## 4. Per-machine sync status

### Current problem

`sync_remote_subdir` discards the exit code, so an unreachable machine looks
like one with no new usage. Sync also runs inside the usage scan: 16 machines,
two transfers each, 15 seconds each can delay local totals by eight minutes.

### Remote worker

Move sync to its own thread, `Remote_Worker` in
`odin/gauge_app/app/remote_ssh.odin`, using the mutex, condition and
shutdown pattern of `Limits_Worker`.

```odin
Sync_End  :: enum u8 { Exited, Timed_Out, Stopped, Not_Started }
Sync_Exit :: struct { end: Sync_End, code: int } // code only for Exited; -1 = killed by a signal

Remote_State  :: enum u8 { Never, Ok, Partial, Failed, Unreachable }
Remote_Report :: struct {
	id:        [64]u8, // identity across reloads
	id_len:    u8,
	name:      [64]u8, // display only
	name_len:  u8,
	state:     Remote_State,
	last_ok:   i64, // 0 = never
	failures:  u32, // consecutive, saturating
}
Remote_Worker :: struct {
	/* thread, mutex, cond, started, pending, shutdown, last_start */
	reports: [REMOTE_MAX_MACHINES]Remote_Report,
	count:   int,
	changed: bool, // reports differ from the last take: publish
	synced:  bool, // a sync finished: request one Refresh
}

classify_sync         :: proc(claude, codex: Sync_Exit) -> Remote_State // never called with Stopped
remote_reports_merge  :: proc(rw: ^Remote_Worker, machines: []Remote_Machine)
remote_worker_request :: proc(rw: ^Remote_Worker) -> bool
remote_worker_take    :: proc(rw: ^Remote_Worker, out: ^Remote_Reports) -> (changed, synced: bool)
remote_worker_signal  :: proc(rw: ^Remote_Worker) // set shutdown, wake; does not join
remote_worker_destroy :: proc(rw: ^Remote_Worker) // signal, join, free; idempotent
```

- The scan only walks `remote-cache`, merges reports and requests a sync. It
  never waits for the network. `Dir_Cache.remote` points to the worker; nil
  means no sync.
- `remote_worker_request` takes the mutex and returns false if `shutdown` is
  set or the interval has not elapsed. Otherwise it sets `pending` and starts
  the thread on first use. With no machines file there is no extra thread.
- The worker loads its own machine list for each sync, so it borrows nothing
  from the scan. It updates each report under the mutex when that machine
  finishes.
- Make the executable path a worker field, so tests can use a local shim.
- Raise the per-transfer limit to 120 seconds. At 15 seconds one large file
  may be killed on every attempt and never finish.

### Report lifecycle

- **Seeding.** Every scan calls `remote_reports_merge` with the list it just
  loaded, before it returns. A new id gets a `Never` report, a known id keeps
  `state`, `last_ok` and `failures` even if renamed or reordered, and a removed
  id disappears. Set `changed` only if something differs. This covers startup,
  since usage is first shown after a scan, and every edit of the machines file.
- **Adoption.** `app_next` takes reports after it consumes the worker
  completion and before it builds a snapshot, so the first Ready snapshot
  already has them. `changed` sets `publish_pending`; `synced` requests one
  Refresh. A merge never sets `synced`, so scans cannot trigger each other.
- **Relative time.** On each minute change, also set `publish_pending` if a
  report that is not `Ok` has `last_ok > 0`. Otherwise "2h ago" would stop
  advancing.
- **Persistence.** Reports live in memory only. After a restart the text says
  `since launch`, not that the machine was never synced.

### Process execution

`run_cmd_bounded` returns `(-1, false)` for a timeout, a shutdown and a failed
fork alike. Move its body to `run_cmd_exit`, which returns the output and a
`Sync_Exit`, and keep `run_cmd_bounded` as a wrapper with its current results.

Pass the worker's real `shutdown` and `mutex`. The current dummy flag delays
quitting by up to 15 seconds. After `Stopped`, leave the report unchanged.

Concurrent children can inherit each other's descriptors, because close-on-exec
is set only after the fork. The app forks in two places, `run_cmd_bounded` and
`run_agy_pty`. Guard both with one package-level `fork_mutex`:

1. Allocate argv and every other string first.
2. Lock. Create the pipes, or call `openpty`.
3. Set `FD_CLOEXEC` on **every** new descriptor. Use a separate `set_cloexec`:
   `set_nonblock_cloexec` would also make the child's ends nonblocking.
4. Fork. The parent unlocks at once, also when the fork or a step above fails.
   The child never touches the mutex.

`dup2` clears the flag on descriptors 0 to 2, so the child keeps its own
standard streams.

### Shutdown order

The usage worker calls into `Remote_Worker` and uses `Dir_Cache`, so it must be
joined before either is destroyed.

1. When quitting starts, `app_observe` and `app_next` signal both workers. That
   stops a running transfer early.
2. After `ra.run` returns: signal both, join `ctx.worker` with
   `gauge.stop_worker`, stop the limits worker, then `remote_worker_destroy`.
3. For early returns, register `defer dir_cache_destroy`, then
   `defer remote_worker_destroy`, then `defer gauge.destroy_worker`. They run in
   reverse. Today `dir_cache_destroy` is registered last, so a failed limits
   reader start frees the cache while the scan may be using it (A19).
4. The session lock is released after all of this, so no transfer can write to
   `remote-cache` under another instance.

### Classification

| Claude and Codex results | State |
|---|---|
| Both exit 0, or one exits 0 and the other reports a missing source (23) | Ok |
| One exits 0, the other ends in any other way | Partial |
| Neither exits 0; any exit 255 or `Timed_Out` | Unreachable |
| Neither exits 0; anything else, including `Not_Started` | Failed |

`Ok` updates `last_ok` and resets `failures`; other states keep `last_ok`.
Code 23 also covers some partial transfers, and macOS versions ship different
rsync implementations. Record the actual codes from the system binary before
fixing this table. Exit 255 does not separate network from login errors, so
the UI text must not claim a specific cause.

### Display

Add `Source_Input.status_note: string`, borrowed, at most 160 bytes. Both
owners use fixed buffers, like `tz_label`, so nothing needs freeing:

- `Bank.status_note: [160]u8` and `status_note_len: u8`. `fill_ready` formats
  into it and `snap.source.status_note` borrows it.
- `Source_Data.status_note: [160]u8` and `status_note_len: u8`, copied in
  `source_build`.

Cut at a rune boundary. The host builds one line, worst state first in the
order Unreachable, Failed, Partial, Never:

| State | Text |
|---|---|
| Unreachable | `buildbox unreachable, last synced 2h ago (+1 more)` |
| Failed | `buildbox sync failed, last synced 2h ago` |
| Partial | `buildbox partly synced` |
| Never | `buildbox not synced yet` |
| Any failure with `last_ok == 0` | `..., not synced since launch` |

An empty note draws nothing.

Totals include every machine in every grouping, so show the note regardless of
grouping. Draw it amber and right-aligned in the Overview header, in the cell
`{r.x+124, r.y+14, r.w-196, 24}`, which stays visible when collapsed. In Empty
mode append it to the empty message, which uses the same cell.

### Invariants and tests

- R1: Remote work never blocks a local scan, and quitting never waits for a
  transfer to finish.
- R2: A failure keeps the last good `remote-cache` files and `last_ok`.
- R3: Any state other than Ok is visible in every grouping.
- R4: No request is accepted after shutdown is signaled, and `Remote_Worker`
  outlives every caller.

New `odin/gauge_app/app/remote_ssh_test.odin`:

- `remote_parse_compact_and_rust` and `remote_parse_rejects_unsafe`.
- `remote_parse_dedupes_ids` and `remote_parse_name_bounds`.
- `remote_parse_user_and_host_no_leak`: separate `user` and `host`, and a port.
- `remote_classify_table`: every row above, including timeout and signal.
- `remote_reports_merge_by_id`: rename, reorder, remove, add; history kept.
- `remote_shim_failure_then_recovery`: `last_ok` is kept, then advances.
- `remote_stop_kills_running_sync`: a sleeping shim; stop returns promptly and
  the report is unchanged.
- `remote_request_after_shutdown_refused`: also while a scan is requesting.
- `remote_scan_does_not_wait`: a scan completes while the shim sleeps.
- `remote_note_minute_tick`: the relative time advances with no new sync.
- `fork_no_fd_leak`: run the pipe and PTY paths at once with shims that list
  `/dev/fd`; neither sees the other's descriptors.

Add `odin/gauge_app/remote_status.qnt` with one local scan, two machines and a
quit. Invariants: `last_ok` never decreases, `Ok` implies `last_ok > 0`, local
scan completion is enabled in every remote state, and the remote worker is
destroyed only after the scan worker is joined. It is small enough to check
with TLC as well as the simulator.

## 5. Audit of commit `138bbe6`

The commit changed one test file, extending the grouping bound in
`filter_prefs_test.odin`. The other features in it have no direct tests.

### Fix first

| ID | Finding | Fix |
|---|---|---|
| A1 | **Subday usage can vanish.** `fold_map_to_limit` runs separately for daily and subday cells, so each may keep different directories. `fold_subday_views` skips keys missing from the daily catalog. | One shared fold plan, below |
| A2 | **Cells are dropped after folding.** If the second fold still exceeds the limit, the pack loops `break`. With 30 days, 3 sources and 17 machines, 1530 keys exceed 1024 even with one model. | Same plan |
| A3 | **One bad machine name drops all later cells.** `name` is unchecked; over 256 bytes makes `pack_identity` fail, and the loop breaks. | Validate name: 1 to 64 bytes, single line, not `local`; else use the id |
| A4 | **Duplicate machine ids double usage.** Both entries walk the same `remote-cache/<id>`, and each file is folded twice. | Keep the first entry per id; also dedupe `files` by file id |
| A5 | **Custom hours ignored outside automatic sessions.** `refresh_worker` never reads `custom_cycle_hours`, but the tray says custom hours. | Below |
| A6 | **Unauthorized is lost with no observations.** `publish_limits` applies it only when a response exists; `ready_unavailable` then writes Unavailable. | Below |

#### Shared fold plan (A1, A2)

Compute one level and apply it to both maps. Rebuild from the original maps at
each level, rank by daily cost, and raise the level until everything fits:

0. No folding.
1. Keep the 12 costliest directories; ties break by `dir_id`. The current
   unstable ordering makes ties depend on map iteration.
2. Drop all directories and efforts.
3. Also keep only the 8 costliest models; ties break by `model_id`. The rest
   become `other`.
4. All models become `other` and all machines become `(all machines)`.

"Fits" means both cell counts are within their limits **and** packing succeeds.
`IDENTITY_POOL_BYTES` (548,864) is proved sufficient only for machine, agent
and model. Directories (256 bytes) and efforts (32) can exceed it at levels 0
to 3, and the pack loops currently discard the `ok` from `pack_optional_span`.
Check it, and `pack_identity`, for every cell. On failure, reset only `used`,
`cell_count` and `subday_count`, then try the next level.

- `other` and `(all machines)` are sentinel ids, `FOLD_MODEL_OTHER` and
  `FOLD_MACHINE_ALL`, both `max(u16)`. The pack step maps them to text. Real
  model ids stop at 65534 and machine ids at 16, so neither can collide. Never
  intern these names into `dc.models`: they would be saved in the cache.
- Level 4 has at most `30 * 3 = 90` daily keys and `7 * 96 * 3 = 2016` subday
  keys, and needs at most 41 pool bytes: 14 for the machine, 5 for the model
  and 22 for the three agent names. This holds only if every bucket has
  `source < 3` and starts on a 15-minute boundary, so A16 checks both on load.
- The subday window lies inside the daily window and shares the plan, so every
  subday string is already packed by a daily cell. `pack_optional_span` needs
  no subday search.

If level 4 fails, the scan fails. `refresh_core` maps every `!ok` to Canceled;
change it to return Canceled only when `stop_requested`, and otherwise
`fail_result(job, .Projection, ...)`. No path may `break` out of packing.

New `odin/gauge_app/proofs/FoldPlan.lean` proves both level 4 cell bounds from
those two preconditions, the 41-byte bound, and that remapping keys preserves
sums.

#### Custom hours outside automatic sessions (A5)

- `restore_and_seed` reads the saved hours and builds snapshot 1 before
  `dir_scan` is installed. Move `dir_cache_init` and the `dir_scan` setup before
  it, with the defers ordered as in section 4.
- `effective_custom_hours(c)` returns 0 when `c.worker.dir_scan == nil`. Use it
  for the job, the tray cycle and the panel. The saved file is not changed.
- Add `Settings_Panel.scan_controls_hidden: bool`, true when `dir_scan` is nil.
  It is negative so that a zero panel keeps today's behavior and the frozen
  tests still pass. Compare it in `panel_changed`. When set, `CYCLE_CUSTOM` and
  `CACHE_CLEAR` are skipped by painting, hit testing, Tab order and
  accessibility, and `general_enabled` returns false. The host ignores both
  ids as well.

#### Unauthorized (A6)

- Move the mask step out of `publish_limits` into `apply_unauthorized`, and
  call it in `build_snapshot` after `ready_unavailable`. It still changes only
  providers that are Unavailable.
- `app_next` republishes only when `lres != c.cached_limits`, which is false if
  the mask changes while `rate-limits.json` is absent or unchanged. Add
  `Ctx.last_unauthorized_mask`; compare it with an atomic load each turn, and
  set `publish_pending` when it differs.

### Fix next

| ID | Finding | Fix |
|---|---|---|
| A7 | "Cache cleared" and "custom cycle updated" never show: `do_step(.Refresh)` clears feedback right after it is set. | Set feedback after the step |
| A8 | `shorten_directory` cuts at 120 bytes and can split a UTF-8 character. `sanitized_projection` does not clean directories, so Directories silently falls back to Agents. | Cut at a rune boundary; clean `directory` and `effort` |
| A9 | `sanitized_projection` cleans `sessions` but not `subday_sessions`, so a cleaned model or machine loses its subday bars. | Clean both slices |
| A10 | An automatic fallback to Agents is saved as the user's grouping, because `view_of` records `a.grouping`. | Persist only user-selected groupings |
| A11 | Custom hours shows as "Daily Budget" on the Overview card. | Add `custom_hours` to `ds.Budget`; title `Rolling Nh Budget` |
| A12 | Rust `machines.json` uses `displayName`, which the parser does not read, so ids are shown. Its proxy, identity-file and custom directory settings are ignored too. | Read `displayName`; skip and report entries with settings we cannot honor |
| A13 | `safe_remote_dir` is a deny list that allows `<`, `>`, `(`, `)`, `*` and `?`, which a remote shell may interpret. | Allow only letters, digits and `/._-~+@`; `~` only at the start |
| A14 | Superseded scans run to completion: `dir_scan` receives `shutdown_flag`, not the per-job stop. | Pass `&w.cancel_flag`; `stop_worker` sets it too, so it covers both |
| A15 | `Dir_Cache.files` is never pruned. Remote updates replace inodes, so old entries accumulate. | Below |
| A16 | `dir_cache_load` re-interns names. If two collapse to one, later ids shift and usage gets the wrong directory. Ids, sources and bucket times are not range-checked, and a rejected file leaves the part already read. | Below |
| A17 | An expired Claude token is reported as Unauthorized, though the CLI may renew it on next use. The mark also survives sign-out. | Reserve Unauthorized for HTTP 401/403; clear it when credentials are absent |
| A18 | `remote_ssh.odin` loses two strings: the `user@host` string in `parse_remote_machines` uses the worker's temporary allocator, and the inline ` -p N` string in `sync_remote_subdir` is never freed. The scan arena hides the second today; the new worker would not. | Allocate both with `a` in named variables and `delete` them |
| A19 | `dir_cache_destroy` runs before the worker is joined on an early return from `run_session`. | Defer order in section 4 |
| A20 | `odin/resident_app/toolbar_test.odin:52` expects three groupings, but there are now five. | Expect `m1`, `local`, `(unknown)`, `default`, `Agents`; confirm the middle two against the fixture |

**A15, pruning.** Run after a complete walk and before `dir_cache_save`:

- Drop unseen entries of enabled sources whose mtime is at least `min_mtime`.
  Older entries were not walked, so "unseen" says nothing about them.
- Drop entries of any source with mtime below
  `min(today_ord * 86400 - CACHE_LOOKBACK_SECS, min_mtime)`. Using today alone
  would evict the files of an older period on every scan while the user is
  viewing it.
- Set `dc.dirty = true` if anything was dropped.
- A walk is incomplete if it was stopped or a directory read failed for any
  reason other than a missing directory. `walk_jsonl_dir` ignores read errors
  today and must report them. Skip pruning then.

**A16, loading.** Append stored names verbatim. Reject the file if any bucket
has a model, directory or effort id out of range, `source >= 3`, or
`bucket_15m % 900 != 0`, or if a file entry has `source >= 3`. On rejection
call `dir_cache_reset_entries`, so the next scan starts cold instead of using a
partial load.

Known limit: custom hours works on 15-minute buckets, so the oldest partial
bucket is excluded. Document this rather than changing the cache format.

### Missing tests

| Area | Tests |
|---|---|
| Fold plan | A1 and A2 with more than 1024 daily keys and different top directories per window: daily, subday and source totals agree. Equal costs give the same result for any insertion order. Long labels exhaust the pool at level 0: a higher level succeeds and totals agree. `other` never appears in the saved cache |
| Grouping | A8 with a long Japanese path. A9, A10, A20 |
| Clear Cache | Entries and file removed, totals equal a cold scan, request during a running scan still rescans, `remote-cache` untouched, feedback visible |
| Cache file | A15: a period older than 39 days keeps its entries across two scans; a removed file is dropped; an unreadable directory prevents pruning. A16: each bad field rejects the file and the next scan is cold |
| Custom hours | Preset cycle, unknown saved value goes to Off, file values 720 and 721, wrong size, spend at the cutoff and across midnight, A11. A5: snapshot 1 already shows custom hours in an automatic session; explicit sessions hide both controls and use Daily/Weekly |
| CLI paths | Valid override, relative path, directory, missing or non-executable file, invalid JSON, 16 KiB limit. Directories pass `X_OK` today and need a regular-file check |
| Unauthorized | 401/403 set, success clears, 429 and network errors keep, disabled provider hidden, stale observation wins, A17. A6: a mask change with no `rate-limits.json` republishes once |
| Remote SSH | Section 4, plus A3, A4, A12, A13, A18 |

## Implementation order

Each step is one reviewable change with its tests.

1. Verification gates: `tests/test_lean_inventory.py`, `check.py` and A20.
   Later steps need a passing baseline.
2. A1 to A4, A16 and A19 with `FoldPlan.lean`. Totals must be right before
   adding labels, and the level 4 bound depends on A16.
3. A5 to A11, A14.
4. Shared reader, admission checks and colors.
5. Machine ids and directory names.
6. `dashboard-view-v1`, proofs, selection, then collapse.
7. Remote worker and status, with A12, A13, A15, A18. Then A17.

## Verification

- `tests/test_lean_inventory.py` fails for any tracked `*.lean` file missing
  from `GATES`. `FilterPrefs.lean` is tracked and missing now. Map it and
  `FoldPlan.lean` to `("odin/gauge_app/check.py", "proof")`, and prove both
  there with `raven lean prove`. The inventory also requires that `check.py`
  names each file.
- Add `filter_prefs.qnt` and `remote_status.qnt` to `odin/gauge_app/check.py`
  the way `query.qnt` is run: check, directed runs, simulation with the Rust
  backend. Run TLC on `remote_status.qnt` only; the state space of
  `filter_prefs.qnt` is too large.
- The new button lies left of the drag points that `drag_test.odin` and the
  `panel_order` replay use. Both must pass unchanged. If one fails, fix the
  hit test, not the test.
- `.riela/workflows/rust-parity-loop/verify.py` runs only three named app
  tests and never `odin/resident_app`. Extend `ODIN_TEST_NAMES` with every new
  app test and add the resident tests, or a green run says nothing about these
  features.

```sh
python3 -B tests/ui_boundary.py
python3 -B tests/test_lean_inventory.py
lean odin/gauge_app/proofs/FilterPrefs.lean
lean odin/gauge_app/proofs/FoldPlan.lean
quint run --invariant=inv --max-samples=1000 odin/gauge_app/filter_prefs.qnt
quint run --invariant=inv --max-samples=1000 odin/gauge_app/remote_status.qnt
mise run test
mise run build:gauge-bundle
```

Before accepting steps 4 to 7, check the bundled app: override colors in both
charts, a renamed directory after one refresh, collapse and selection after
relaunch, and one unreachable machine that later recovers. Compare resident
memory with the 14 to 37 MB baseline.
