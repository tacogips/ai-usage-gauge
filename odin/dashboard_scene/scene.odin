package dashboard_scene

// Interactive usage overview scene on the public Gekko ui, text and bridge
// APIs. One caller-owned Scene owns one stable double-buffered ui.Window,
// the reducer state, the admitted source, shaped labels and the semantic ID
// registry. Every changing operation is one atomic transaction: validate,
// reduce into a private candidate, stage everything fallible, publish, and
// only then perform infallible swaps. A failure leaves the previous view,
// bindings and state untouched.

import "base:intrinsics"
import "core:math"
import "core:mem"
import dst "state"
import po "panel_order"
import uw "../usage_windows"
import bridge "../../vendor/gekko/bridge"
import gpu "../../vendor/gekko/gpu"
import ui "../../vendor/gekko/ui"

DEFAULT_REASON :: "Usage unavailable"
MAX_REASON_BYTES :: 160

Scene :: struct {
	allocator:   mem.Allocator,
	win:         ui.Window,
	st:          dst.State,
	src:         Source_Data,
	labels:      [dynamic]Label,
	reg:         [dynamic]Reg_Entry,
	next_id:     u64,
	reason:      string, // owned; shown in Error mode
	busy:        bool,
	initialized: bool,
	resident:    bool, // transmitting resident style: no root C_BG fill
	last_reject: dst.Reject,
	// Frames above this many quads degrade rounded corners and progress
	// rings to cheaper shapes. 0 = uncapped.
	quad_budget: int,
	held:        Held, // facts about the source removed by Loading/Error
	// Semantic ID registry indexes (see reg_id).
	reg_int:     map[i64]ui.ID,
	reg_name:    map[string]ui.ID,
	reg_idx:     map[ui.ID]int,
	// Per-scene shaped-line cache and reusable per-frame buffers.
	shapes:      map[string]^Shaped,
	shape_epoch: u64,
	ell:         [dynamic]Ellipsis_Entry,
	key_buf:     [dynamic]u8,
	evict:       [dynamic]string,
	ops_buf:     [dynamic]Op,
	labels_spare: [dynamic]Label,
	// layout_compute is a pure function of its key; one turn asks for the
	// same layout several times (pick, panel hit, plot hit, toolbar).
	lay_key:     Layout_Key,
	lay:         dst.Layout,
	lay_ok:      bool,
	lay_valid:   bool,
	// Resident-only hover state for sub-day (15m / 1h / 6h) charts.
	subday_hover_active: bool,
	subday_hover_ci:     int,
	subday_hover_idx:    int,
	// Keyboard focus ring visibility: true only after keyboard focus navigation,
	// cleared on pointer clicks so clicking/double-clicking never alters button style.
	keyboard_focus:      bool,
	// Resident-only multi-select provider bitmask (0 = All; bits 0..63 = catalog indices).
	selected_mask:       u64,
}

@(private)
multi_selected_count :: proc(s: ^Scene) -> int {
	if s == nil || !s.resident { return 0 }
	return int(intrinsics.count_ones(s.selected_mask))
}

@(private)
has_multi_select :: proc(s: ^Scene) -> bool {
	return s != nil && s.resident && intrinsics.count_ones(s.selected_mask) >= 2
}

@(private)
is_provider_selected :: proc(s: ^Scene, st: dst.State, idx0: int) -> bool {
	if s != nil && s.resident && s.selected_mask != 0 {
		return idx0 >= 0 && idx0 < 64 && (s.selected_mask & (u64(1) << u64(idx0))) != 0
	}
	return st.provider == i64(idx0 + 1)
}

@(private)
visible_provider_mask :: proc(src: ^Source_Data, r: dst.Range) -> u64 {
	if src == nil { return 0 }
	P := len(src.catalog)
	mask: u64
	for j in 0 ..< min(P, 64) {
		vi := view_index(P, r, i64(j) + 1)
		if vi >= 0 && vi < len(src.empty) && !src.empty[vi] {
			mask |= u64(1) << u64(j)
		}
	}
	return mask
}

@(private)
normalize_selected_mask :: proc(mask: u64, src: ^Source_Data, r: dst.Range) -> (out_mask: u64, provider: i64) {
	vis := visible_provider_mask(src, r)
	m := mask & vis
	if m == 0 || (intrinsics.count_ones(vis) >= 2 && m == vis) {
		return 0, 0
	}
	if intrinsics.count_ones(m) == 1 {
		return m, i64(intrinsics.count_trailing_zeros(m)) + 1
	}
	return m, 0
}

Layout_Key :: struct {
	w, h, providers: i64,
	resident:        bool,
	subscriptions:   int,
	order:           po.Order,
	empty:           bool,
	sidebar_folded:  bool,
	collapsed:       dst.Panel_Set,
}

@(private)
layout_cached :: proc(s: ^Scene, w, h, providers: i64, resident: bool, subscriptions: int, order: po.Order, empty: bool, sidebar_folded := false, collapsed := dst.Panel_Set{}) -> (dst.Layout, bool) {
	key := Layout_Key{w, h, providers, resident, subscriptions, order, empty, sidebar_folded, collapsed}
	if !s.lay_valid || s.lay_key != key {
		s.lay, s.lay_ok = dst.layout_compute(w, h, providers, resident, subscriptions, order, empty, sidebar_folded, collapsed)
		s.lay_key, s.lay_valid = key, true
	}
	return s.lay, s.lay_ok
}

Ellipsis_Entry :: struct {
	size, adv: f64,
}

// What a resident dashboard needs from the removed source to restore the
// user's view when the next source arrives.
Held :: struct {
	valid:         bool,
	grouping:      Grouping,
	history_days:  i64,
	first_ordinal: i64,
	key:           string, // owned filtered provider key, "" for All
	has_key:       bool,
}

@(private)
held_destroy :: proc(h: ^Held, a: mem.Allocator) {
	uw.delete_string(h.key, a)
	h^ = {}
}

// Capture the facts about the committed Ready source before it is removed.
@(private)
held_capture :: proc(s: ^Scene) -> (h: Held, ok: bool) {
	if s.st.status != .Ready {
		return {}, true
	}
	h = Held{valid = true, grouping = s.src.grouping, history_days = s.src.history_days, first_ordinal = s.src.first_ordinal}
	if s.st.provider > 0 && s.st.provider <= i64(len(s.src.catalog)) {
		k, cok := uw.clone_string(s.src.catalog[s.st.provider - 1], s.allocator)
		if !cok {
			return {}, false
		}
		h.key, h.has_key = k, true
	}
	return h, true
}

// Fields that change what is drawn. The press candidate, chart capture
// bookkeeping and wheel residues do not.
@(private)
render_equal :: proc(a, b: dst.State) -> bool {
	x, y := a, b
	x.press, y.press = {}, {}
	x.chart, y.chart = {}, {}
	x.rx, y.rx = 0, 0
	x.ry, y.ry = 0, 0
	return x == y
}

// What one input transaction did.
Outcome :: struct {
	period: i64,
	changed: bool,
	quit:    bool,
	reject:  dst.Reject, // reducer refusal (nothing changed)
}

// Read-only borrowed view of the committed frame. Valid until the next
// successful publication or destroy.
View :: struct {
	commands: []ui.Command,
	labels:   []Label,
}

Observation :: struct {
	state:      dst.State,
	mode:       dst.Mode,
	detail_day: i64,
	max_sx:     i64,
	max_sy:     i64,
	providers:  int,
}

Pick_Result :: struct {
	kind:   ui.Pick_Kind,
	id:     ui.ID,
	target: dst.Target,
}

@(private)
source_info :: proc(src: ^Source_Data) -> dst.Source {
	if src == nil || src.empty == nil {
		return dst.Source{}
	}
	return dst.Source{providers = i64(len(src.catalog)), empty = src.empty}
}

@(private)
reg_rollback :: proc(s: ^Scene, mark: int, id_mark: u64) {
	for i in mark ..< len(s.reg) {
		reg_unmap(s, s.reg[i])
		uw.delete_string(s.reg[i].name, s.allocator)
	}
	resize(&s.reg, mark)
	s.next_id = id_mark
}

// Publish a staged frame. On success the labels move into the scene and the
// frame is emptied; on failure the frame still belongs to the caller.
@(private)
publish :: proc(s: ^Scene, vp: dst.Viewport, f: ^Frame) -> Error {
	bounds := ui.Rect{0, 0, f32(vp.w), f32(vp.h)}
	if ui.begin_frame(&s.win, bounds) != .None {
		return .Frame
	}
	for o in f.ops {
		e: ui.Frame_Error
		switch o.kind {
		case .Fill:
			e = ui.add_decoration(&s.win, o.rect, .Ordinary, o.color)
		case .Target:
			e = ui.add_target(&s.win, o.id, o.rect, .Ordinary, true, o.color)
		case .Push:
			e = ui.push_clip(&s.win, o.rect)
		case .Pop:
			e = ui.pop_clip(&s.win)
		}
		if e != .None {
			ui.abort_frame(&s.win)
			return .Frame
		}
	}
	if _, e := ui.commit_frame(&s.win); e != .None {
		ui.abort_frame(&s.win)
		return .Frame
	}
	old := s.labels
	s.labels = f.labels
	f.labels = nil
	clear(&old)
	f.labels = old // the old published list becomes the next frame's buffer
	frame_release(s, f)
	shapes_evict(s)
	return .None
}

@(private)
stage_and_commit :: proc(s: ^Scene, cand: dst.State, src: ^Source_Data, reason: string) -> Error {
	mark := len(s.reg)
	id_mark := s.next_id
	f, e := build_frame(s, cand, src, reason)
	if e == .None {
		// Eviction after publication must not allocate: reserve it now.
		if rerr := reserve(&s.evict, len(s.shapes)); rerr != nil {
			e = .Alloc
		} else {
			e = publish(s, cand.vp, &f)
		}
		if e != .None {
			frame_release(s, &f)
		}
	}
	if e != .None {
		reg_rollback(s, mark, id_mark)
	}
	return e
}

// Initialize a Loading scene at valid metrics. `s` must be a zero record.
init :: proc(s: ^Scene, w, h, scale: i64, allocator := context.allocator) -> Error {
	return init_with_style(s, w, h, scale, allocator, false)
}

// Same parameters as init, for the resident dashboard: the root C_BG fill is
// skipped on every mode so the straight-alpha clear alone supplies the field
// (transmitting over the window backdrop, or solid on fallback). The style
// flag is immutable for the scene's lifetime.
init_resident :: proc(s: ^Scene, w, h, scale: i64, allocator := context.allocator) -> Error {
	return init_with_style(s, w, h, scale, allocator, true)
}

@(private)
init_with_style :: proc(s: ^Scene, w, h, scale: i64, allocator: mem.Allocator, resident: bool) -> Error {
	s^ = {}
	state, ok := dst.init(dst.Viewport{w, h, scale})
	if !ok {
		return .Metrics
	}
	s.allocator = allocator
	s.resident = resident
	state.resident = resident
	s.st = state
	s.next_id = 1
	ui.window_init(&s.win, allocator)
	s.reg = make([dynamic]Reg_Entry, 0, 0, allocator)
	s.reg_int = make(map[i64]ui.ID, allocator)
	s.reg_name = make(map[string]ui.ID, allocator)
	s.reg_idx = make(map[ui.ID]int, allocator)
	s.shapes = make(map[string]^Shaped, allocator)
	s.ell = make([dynamic]Ellipsis_Entry, 0, 0, allocator)
	s.key_buf = make([dynamic]u8, 0, 0, allocator)
	s.evict = make([dynamic]string, 0, 0, allocator)
	s.labels = make([dynamic]Label, 0, 0, allocator)
	s.initialized = true
	s.busy = true
	e := stage_and_commit(s, s.st, nil, "")
	s.busy = false
	if e != .None {
		destroy(s)
		return e
	}
	return .None
}

// Terminal and repeatable.
destroy :: proc(s: ^Scene) {
	if s == nil || !s.initialized {
		return
	}
	a := s.allocator
	ui.window_close(&s.win)
	labels_destroy(&s.labels, a)
	for e in s.reg {
		uw.delete_string(e.name, a)
	}
	delete(s.reg)
	delete(s.reg_int)
	delete(s.reg_name)
	delete(s.reg_idx)
	delete(s.ops_buf)
	delete(s.labels_spare)
	shapes_destroy(s)
	held_destroy(&s.held, a)
	source_destroy(&s.src)
	uw.delete_string(s.reason, a)
	s^ = {}
}

// Replace the usage source. The whole replacement is admitted, precomputed and
// published atomically; defaults are restored.
replace_source :: proc(s: ^Scene, in_: Source_Input, scratch := context.temp_allocator) -> Error {
	if s == nil || !s.initialized {
		return .Closed
	}
	if s.busy {
		return .Busy
	}
	s.busy = true
	defer s.busy = false
	fresh, e := source_build(in_, s.allocator, scratch)
	if e != .None {
		return e
	}
	return source_commit(s, &fresh)
}

// Adopts a source already built with this scene's allocator (for example by the
// resident driver's admission step). Ownership of `fresh` transfers exactly once:
// on commit its storage moves into the scene and `fresh^` is zeroed; on any error
// or rejection it is destroyed and zeroed. The caller never frees it afterwards.
replace_source_data :: proc(s: ^Scene, fresh: ^Source_Data) -> Error {
	if fresh == nil {
		return .Malformed
	}
	if s == nil || !s.initialized {
		source_destroy(fresh)
		fresh^ = {}
		return .Closed
	}
	if s.busy {
		source_destroy(fresh)
		fresh^ = {}
		return .Busy
	}
	s.busy = true
	defer s.busy = false
	return source_commit(s, fresh)
}

// Fold or expand the resident Filters left pane and recompute layout.
toggle_sidebar :: proc(s: ^Scene) -> Error {
	if s == nil || !s.initialized { return .Closed }
	if s.busy { return .Busy }
	if !s.resident || s.st.status != .Ready { return .None }
	s.busy = true
	defer s.busy = false
	cand := s.st
	cand.sidebar_folded = !cand.sidebar_folded
	cand.focus = {}
	cand.hover = {}
	cand.press = {}
	mx, my := dst.max_offsets(cand, source_info(&s.src))
	cand.sy = min(my, cand.sy)
	cand.sx = mx if !cand.away_from_end else min(mx, cand.sx)
	if e := stage_and_commit(s, cand, &s.src, s.reason); e != .None {
		return e
	}
	s.st = cand
	s.subday_hover_active = false
	return .None
}

// Collapse or expand one panel of a resident dashboard.
toggle_panel :: proc(s: ^Scene, panel: po.Panel) -> Error {
	if s == nil || !s.initialized { return .Closed }
	if s.busy { return .Busy }
	if !s.resident || s.st.status != .Ready || panel == .None { return .None }
	s.busy = true
	defer s.busy = false
	cand := s.st
	cand.collapsed ~= {panel}
	cand.focus = {}
	cand.hover = {}
	cand.press = {}
	cand.drag = {}
	cand.chart = {}
	mx, my := dst.max_offsets(cand, source_info(&s.src))
	cand.sy = min(my, cand.sy)
	cand.sx = mx if !cand.away_from_end else min(mx, cand.sx)
	if e := stage_and_commit(s, cand, &s.src, s.reason); e != .None {
		return e
	}
	s.st = cand
	s.subday_hover_active = false
	return .None
}

// Select a provider by catalog key (restoring a saved filter). A key that is
// not in the catalog changes nothing.
select_provider :: proc(s: ^Scene, key: string) -> (found: bool, err: Error) {
	if s == nil || !s.initialized { return false, .Closed }
	if s.busy { return false, .Busy }
	if s.st.status != .Ready { return false, .None }
	idx, ok := catalog_index(s.src.catalog, key)
	if !ok { return false, .None }
	if s.resident && !dst.provider_visible(s.st, source_info(&s.src), i64(idx) + 1) { return false, .None }
	if s.st.provider == i64(idx) + 1 { return true, .None }
	s.busy = true
	defer s.busy = false
	cand := s.st
	cand.provider = i64(idx) + 1
	cand.pin = -1
	cand.cursor = dst.days_in_range(cand.range) - 1
	cand.rx, cand.ry, cand.sy, cand.sx = 0, 0, 0, 0
	mx, _ := dst.max_offsets(cand, source_info(&s.src))
	cand.sx = mx
	cand.away_from_end = false
	prev_kf := s.keyboard_focus
	prev_mask := s.selected_mask
	s.keyboard_focus = false
	if s.resident && idx < 64 {
		s.selected_mask = u64(1) << u64(idx)
	}
	if e := stage_and_commit(s, cand, &s.src, s.reason); e != .None {
		s.keyboard_focus = prev_kf
		s.selected_mask = prev_mask
		return false, e
	}
	s.st = cand
	s.subday_hover_active = false
	return true, .None
}

// Select a date range directly (used by resident toolbar actions like Yesterday).
// When `preserve_provider` is true, defer visibility fallback until the next
// source commit arrives for the newly requested period.
select_range :: proc(s: ^Scene, r: dst.Range, preserve_provider := false) -> Error {
	if s == nil || !s.initialized { return .Closed }
	if s.busy { return .Busy }
	if s.st.status != .Ready || (s.st.range == r && s.st.focus == {} && !s.keyboard_focus) { return .None }
	s.busy = true
	defer s.busy = false
	cand := s.st
	cand.range = r
	cand.focus = {}
	prev_kf := s.keyboard_focus
	prev_mask := s.selected_mask
	s.keyboard_focus = false
	if s.resident && !preserve_provider {
		if s.selected_mask != 0 {
			s.selected_mask, cand.provider = normalize_selected_mask(s.selected_mask, &s.src, r)
		} else if cand.provider > 0 && !dst.provider_visible(cand, source_info(&s.src), cand.provider) {
			cand.provider = 0
		}
	}
	cand.pin = -1
	cand.cursor = dst.days_in_range(r) - 1
	cand.rx, cand.ry, cand.sy, cand.sx = 0, 0, 0, 0
	mx, _ := dst.max_offsets(cand, source_info(&s.src))
	cand.sx = mx
	cand.away_from_end = false
	if e := stage_and_commit(s, cand, &s.src, s.reason); e != .None {
		s.keyboard_focus = prev_kf
		s.selected_mask = prev_mask
		return e
	}
	s.st = cand
	return .None
}

// Shared commit path. Always consumes `fresh`: moved into the scene on success,
// destroyed on failure. `fresh^` is zero afterwards in both cases.
@(private)
source_commit :: proc(s: ^Scene, fresh_in: ^Source_Data) -> (e: Error) {
	fresh := fresh_in^
	fresh_in^ = {}
	cand := s.st
	cand.subscriptions = fresh.subscriptions.count
	res := dst.dispatch(&cand, source_info(&fresh), dst.Event{kind = .Source})
	// What the previous source looked like: the committed one, or the facts
	// held while Loading/Error replaced it (resident dashboards only).
	had := s.st.status == .Ready || (s.resident && s.held.valid)
	prev := s.held
	prev_key, prev_has_key := prev.key, prev.has_key
	if s.st.status == .Ready {
		prev = Held{valid = true, grouping = s.src.grouping, history_days = s.src.history_days, first_ordinal = s.src.first_ordinal}
		prev_has_key = s.st.provider > 0 && s.st.provider <= i64(len(s.src.catalog))
		prev_key = s.src.catalog[s.st.provider-1] if prev_has_key else ""
	}
	// A dimension change replaces the catalog, but keeps the date range.
	keep := had && (prev.grouping != fresh.grouping || s.resident)
	if res.reject == .None && keep {
		cand.range = s.st.range
		cand.cursor = dst.days_in_range(cand.range) - 1
		if !s.resident {
			cand.sx, _ = dst.max_offsets(cand, source_info(&fresh))
			cand.sy = 0
			cand.away_from_end = false
		}
	}

	prev_mask := s.selected_mask
	new_mask: u64
	if res.reject == .None && keep && s.resident {
		if prev.grouping == fresh.grouping {
			if s.st.status == .Ready && prev_mask != 0 {
				for j in 0 ..< min(len(s.src.catalog), 64) {
					if prev_mask & (u64(1) << u64(j)) == 0 { continue }
					if idx, found := catalog_index(fresh.catalog, s.src.catalog[j]); found && idx < 64 {
						p_idx := i64(idx + 1)
						if dst.provider_visible(cand, source_info(&fresh), p_idx) {
							new_mask |= u64(1) << u64(idx)
						}
					}
				}
				new_mask, cand.provider = normalize_selected_mask(new_mask, &fresh, cand.range)
			} else if prev_has_key {
				if idx, found := catalog_index(fresh.catalog, prev_key); found {
					p_idx := i64(idx + 1)
					if dst.provider_visible(cand, source_info(&fresh), p_idx) {
						cand.provider = p_idx
						if idx < 64 { new_mask = u64(1) << u64(idx) }
					}
				}
			}
		}
		if prev.grouping == fresh.grouping {
			// Same grouping and period: keep the pinned and cursor days by
			// date, which survives the window sliding forward.
			n := dst.days_in_range(cand.range)
			shift := fresh.first_ordinal - prev.first_ordinal
			if s.st.pin >= 0 {
				p := s.st.pin - shift
				cand.pin = p if p >= 0 && p < n else -1
			}
			c := s.st.cursor - shift
			cand.cursor = clamp(c, 0, n - 1)
		}
		mx,my := dst.max_offsets(cand,source_info(&fresh))
		// Reset vertical scroll on grouping change so the top of the new filter list is visible.
		cand.sy = 0 if prev.grouping != fresh.grouping else min(my,s.st.sy)
		cand.focus = {}
		cand.sx,cand.away_from_end = mx,false
		if mx > 0 {
			if fresh.history_days < prev.history_days {
				cand.sx,cand.away_from_end = 0,true
			} else if fresh.history_days == prev.history_days && s.st.away_from_end {
				cand.sx,cand.away_from_end = min(mx,s.st.sx),true
			}
		}
	}
	if res.reject != .None {
		s.last_reject = res.reject
		source_destroy(&fresh)
		return .Rejected
	}
	prev_kf := s.keyboard_focus
	if keep && s.resident { s.keyboard_focus = false }
	s.selected_mask = new_mask
	if e = stage_and_commit(s, cand, &fresh, s.reason); e != .None {
		s.keyboard_focus = prev_kf
		s.selected_mask = prev_mask
		source_destroy(&fresh)
		return e
	}
	source_destroy(&s.src)
	s.src = fresh
	s.st = cand
	s.subday_hover_active = false
	held_destroy(&s.held, s.allocator)
	reg_prune_days(s)
	return .None
}

// Day identities outside the committed 30-day window can never be picked
// again. Drop them so the registry does not grow with every new day.
@(private)
reg_prune_days :: proc(s: ^Scene) {
	lo := s.src.first_ordinal
	hi := lo + DAYS
	w := 0
	for e, i in s.reg {
		if e.kind == .Day && (e.ord < lo || e.ord >= hi) {
			reg_unmap(s, e)
			uw.delete_string(e.name, s.allocator)
			continue
		}
		if w != i {
			s.reg[w] = e
			s.reg_idx[e.id] = w
		}
		w += 1
	}
	resize(&s.reg, w)
}

// Show Loading or Error. Any previous source and its values are removed. A
// reason must be 1-160 bytes of valid single-line UTF-8, otherwise a fixed
// message is shown.
set_status :: proc(s: ^Scene, status: dst.Status, reason := "") -> Error {
	if s == nil || !s.initialized {
		return .Closed
	}
	if s.busy {
		return .Busy
	}
	if status == .Ready {
		s.last_reject = .Invalid
		return .Rejected
	}
	s.busy = true
	defer s.busy = false
	shown := reason if (len(reason) <= MAX_REASON_BYTES && single_line_ok(reason)) else DEFAULT_REASON
	owned, ok := uw.clone_string(shown, s.allocator)
	if !ok {
		return .Alloc
	}
	nheld, hok := held_capture(s)
	if !hok {
		uw.delete_string(owned, s.allocator)
		return .Alloc
	}
	cand := s.st
	res := dst.dispatch(&cand, dst.Source{}, dst.Event{kind = .Status, status = status})
	if res.reject != .None {
		uw.delete_string(owned, s.allocator)
		held_destroy(&nheld, s.allocator)
		s.last_reject = res.reject
		return .Rejected
	}
	if e := stage_and_commit(s, cand, nil, owned); e != .None {
		uw.delete_string(owned, s.allocator)
		held_destroy(&nheld, s.allocator)
		return e
	}
	if nheld.valid {
		held_destroy(&s.held, s.allocator)
		s.held = nheld
	}
	source_destroy(&s.src)
	uw.delete_string(s.reason, s.allocator)
	s.reason = owned
	s.st = cand
	s.selected_mask = 0
	s.subday_hover_active = false
	return .None
}

// Reduce one event and republish when anything observable changed.
dispatch :: proc(s: ^Scene, ev: dst.Event) -> (out: Outcome, err: Error) {
	if s == nil || !s.initialized {
		return {}, .Closed
	}
	if s.busy {
		return {}, .Busy
	}
	s.busy = true
	defer s.busy = false
	prev_mask := s.selected_mask
	// Detect resident multi-select provider activation before dst.dispatch resets press.
	prov_act := false
	prov_idx := i64(-1)
	if s.resident && s.st.status == .Ready {
		if ev.kind == .Pointer && ev.pk == .Up && s.st.press.valid && s.st.press.target.kind == .Provider && ev.target == s.st.press.target {
			prov_act = true
			prov_idx = ev.target.index
		} else if ev.kind == .Key && ev.key == .Activate && s.st.focus.kind == .Provider {
			prov_act = true
			prov_idx = s.st.focus.index
		}
	}
	cand := s.st
	res := dst.dispatch(&cand, source_info(&s.src), ev)
	if res.reject != .None {
		s.last_reject = res.reject
		return Outcome{reject = res.reject}, .None
	}
	out.quit = res.quit
	out.period = res.period
	new_mask := prev_mask
	if s.resident && s.st.status == .Ready {
		if prov_act {
			cur_mask := prev_mask
			if cur_mask == 0 && s.st.provider > 0 && s.st.provider <= 64 {
				cur_mask = u64(1) << u64(s.st.provider - 1)
			}
			if prov_idx <= 0 {
				new_mask = 0
				cand.provider = 0
			} else if prov_idx <= 64 {
				cur_mask ~= (u64(1) << u64(prov_idx - 1))
				new_mask, cand.provider = normalize_selected_mask(cur_mask, &s.src, cand.range)
			}
			// Reset pin/cursor/scroll cleanly when toggling filters.
			cand.pin = -1
			cand.cursor = dst.days_in_range(cand.range) - 1
			cand.rx, cand.ry = 0, 0
			mx, _ := dst.max_offsets(cand, source_info(&s.src))
			cand.sx = mx
			cand.away_from_end = false
		} else if cand.range != s.st.range && prev_mask != 0 {
			new_mask, cand.provider = normalize_selected_mask(prev_mask, &s.src, cand.range)
		}
	}
	if cand == s.st && new_mask == prev_mask {
		return out, .None
	}
	if render_equal(cand, s.st) && new_mask == prev_mask {
		// Only press, capture bookkeeping or wheel residue moved: commit it
		// without rebuilding or repainting.
		s.st = cand
		return out, .None
	}
	s.selected_mask = new_mask
	if e := stage_and_commit(s, cand, &s.src, s.reason); e != .None {
		s.selected_mask = prev_mask
		return Outcome{}, e
	}
	s.st = cand
	out.changed = true
	return out, .None
}

// ---------------------------------------------------------- host adapters

@(private)
finite :: proc(x: f64) -> bool {
	return x - x == 0
}

@(private)
inside :: proc(s: ^Scene, x, y: f64) -> bool {
	return finite(x) && finite(y) && x >= 0 && y >= 0 && x < f64(s.st.vp.w) && y < f64(s.st.vp.h)
}

@(private)
target_of_id :: proc(s: ^Scene, id: ui.ID) -> dst.Target {
	if i, found := s.reg_idx[id]; found {
		e := s.reg[i]
		switch e.kind {
		case .Range:
			return dst.Target{.Range, e.ord, .Cost}
		case .Provider:
			if e.ord < 0 {
				return dst.Target{.Provider, 0, .Cost}
			}
			if k, ok := catalog_index(s.src.catalog, e.name); ok {
				return dst.Target{.Provider, i64(k) + 1, .Cost}
			}
			return {}
		case .Day:
			n := dst.days_in_range(s.st.range)
			idx := e.ord - (s.src.first_ordinal + DAYS - n)
			if idx < 0 || idx >= n {
				return {}
			}
			return dst.Target{.Day, idx, e.metric}
		}
	}
	return {}
}

// Resolve a logical point. The half-open viewport guard runs first and all
// in-bounds coordinates are floored (target and clip edges are integral).
pick :: proc(s: ^Scene, x, y: f64) -> (Pick_Result, Error) {
	if s == nil || !s.initialized {
		return {}, .Closed
	}
	if s.busy {
		return {}, .Busy
	}
	if !inside(s, x, y) {
		return Pick_Result{kind = .Miss}, .None
	}
	p := ui.window_pick(&s.win, ui.Point{f32(math.floor(x)), f32(math.floor(y))})
	r := Pick_Result {
		kind = p.kind,
		id   = p.id,
	}
	if p.kind == .Target {
		r.target = target_of_id(s, p.id)
	}
	return r, .None
}

// AppKit asks about the activating click before dispatching mouseDown.
// Share the scroll-adjusted header hit test without mutating focus.
panel_header_at :: proc(s: ^Scene, x,y: f64) -> bool {
	panel,_ := panel_at(s,x,y,true)
	return panel != .None
}

@(private)
panel_at :: proc(s: ^Scene, x,y: f64, down: bool) -> (po.Panel,po.Side) {
	if s == nil || !s.initialized || !s.resident || s.st.status != .Ready || !inside(s,x,y) {return .None,.Before}
	mode := dst.mode_of(s.st,source_info(&s.src))
	if mode != .Normal && mode != .Empty {return .None,.Before}
	l,ok := layout_cached(s,s.st.vp.w,s.st.vp.h,dst.visible_provider_count(s.st,source_info(&s.src)),true,s.st.subscriptions,s.st.order,mode == .Empty,s.st.sidebar_folded,s.st.collapsed)
	if !ok || !l.sidebar {return .None,.Before}
	return dst.panel_hit(l,i64(x),i64(y)+s.st.sy,down,s.st.drag.source)
}

@(private)
plot_day :: proc(s: ^Scene,x,y: f64) -> dst.Target {
	if inside(s,x,y) && dst.mode_of(s.st, source_info(&s.src)) == .Normal {
		l, lok := layout_cached(s, s.st.vp.w, s.st.vp.h, dst.visible_provider_count(s.st, source_info(&s.src)), s.resident, s.st.subscriptions, s.st.order, false, s.st.sidebar_folded, s.st.collapsed)
		if lok {
			for p,metric in l.plot {
				px := f64(p.x)
				py := f64(p.y - s.st.sy)
				if x >= px && x < px + f64(p.w) && y >= py && y < py + f64(p.h) {
					// Like the GPUI column picker, include the empty space above a bar.
					n := dst.days(s.st)
					width := dst.history_width(p.w,n,s.resident)
					local := i64(x-px)+s.st.sx
					for i in i64(0)..<n {
						if local < dst.col_edge(i+1,n,width) {return {.Day,i,dst.Metric(metric)}}
					}
				}
			}
		}
	}
	return {}
}

@(private)
plot_subday :: proc(s: ^Scene, x, y: f64) -> (active: bool, ci: int, idx: int) {
	if !s.resident || s.src.granularity == .Daily || !inside(s, x, y) || dst.mode_of(s.st, source_info(&s.src)) != .Normal {
		return false, 0, 0
	}
	P := len(s.src.catalog)
	v := &s.src.views[view_index(P, s.st.range, s.st.provider)]
	nb := i64(len(v.subday_buckets))
	if nb <= 0 { return false, 0, 0 }
	l, lok := layout_cached(s, s.st.vp.w, s.st.vp.h, dst.visible_provider_count(s.st, source_info(&s.src)), s.resident, s.st.subscriptions, s.st.order, false, s.st.sidebar_folded, s.st.collapsed)
	if !lok { return false, 0, 0 }
	for p, metric in l.plot {
		px := f64(p.x)
		py := f64(p.y - s.st.sy)
		if x >= px && x < px + f64(p.w) && y >= py && y < py + f64(p.h) && p.w > 0 {
			bi := clamp(i64((x - px) * f64(nb) / f64(p.w)), 0, nb - 1)
			return true, metric, int(bi)
		}
	}
	return false, 0, 0
}

@(private)
over_plot :: proc(s: ^Scene,x,y: f64) -> bool {
	return plot_day(s,x,y).kind == .Day
}

on_pointer :: proc(s: ^Scene, kind: dst.Pointer_Kind, x, y: f64) -> (Outcome, Error) {
	if s == nil || !s.initialized {
		return {}, .Closed
	}
	t: dst.Target
	if kind != .Leave {
		if !finite(x) || !finite(y) {
			return Outcome{reject = .Invalid}, .None
		}
		r, e := pick(s, x, y)
		if e != .None {
			return {}, e
		}
		t = r.target
	}
	panel,side := po.Panel.None,po.Side.Before
	if s != nil && (kind == .Down || s.st.drag.source != .None) {
		panel,side = panel_at(s,x,y,kind == .Down)
	}
	ev := dst.Event{kind=.Pointer,pk=kind,target=t,panel=panel,side=side}
	if s != nil && s.resident && kind != .Leave {
		if abs(x) > 1e8 {return Outcome{reject=.Invalid},.None}
		ev.qx = i64(x*256)
		if kind == .Move || kind == .Enter || kind == .Down {
			day := plot_day(s,x,y)
			if day.kind == .Day {
				ev.over_plot = true
				ev.target = day
			}
		}
	}
	sub_changed := false
	if s.resident && s.src.granularity != .Daily {
		na, nci, nidx := false, 0, 0
		if kind == .Move || kind == .Enter || kind == .Down {
			na, nci, nidx = plot_subday(s, x, y)
		}
		if na != s.subday_hover_active || (na && (nci != s.subday_hover_ci || nidx != s.subday_hover_idx)) {
			s.subday_hover_active, s.subday_hover_ci, s.subday_hover_idx = na, nci, nidx
			sub_changed = true
		}
	}
	prev_kf := s.keyboard_focus
	kf_changed := false
	if (kind == .Down || kind == .Up) && s.keyboard_focus {
		s.keyboard_focus = false
		kf_changed = true
	}
	out, err := dispatch(s, ev)
	if err != .None {
		s.keyboard_focus = prev_kf
		return out, err
	}
	if (sub_changed || kf_changed) && !out.changed {
		if ce := stage_and_commit(s, s.st, &s.src, s.reason); ce != .None {
			s.keyboard_focus = prev_kf
			return {}, ce
		}
		out.changed = true
	}
	return out, err
}

on_wheel :: proc(s: ^Scene, x, y, dx, dy: f64, precise: bool, shift := false) -> (Outcome, Error) {
	if s == nil || !s.initialized {
		return {}, .Closed
	}
	if !finite(x) || !finite(y) {
		return Outcome{reject = .Invalid}, .None
	}
	qx, qy, ok := dst.quantize_wheel(dx, dy, precise)
	if !ok {
		return Outcome{reject = .Invalid}, .None
	}
	ev := dst.Event {
		kind     = .Wheel,
		qx       = qx,
		qy       = qy,
		over_doc = inside(s, x, y),
	}
	ev.over_plot = over_plot(s,x,y)
	ev.shift = shift
	if s.resident && ev.over_plot && !precise {
		ev.qx,ev.qy = i64(dx*40*256),i64(dy*40*256)
	}
	return dispatch(s, ev)
}

on_key :: proc(s: ^Scene, code: u16, mods: dst.Mods, repeat: bool) -> (Outcome, Error) {
	if s == nil || !s.initialized {
		return {}, .Closed
	}
	prev_kf := s.keyboard_focus
	act := dst.key_action(code, mods, repeat)
	if act == .Tab || act == .Shift_Tab || act == .Left || act == .Right || act == .Home || act == .End || act == .Activate {
		s.keyboard_focus = true
	} else if act == .Escape {
		s.keyboard_focus = false
	}
	out, err := dispatch(s, dst.Event{kind = .Key, key = act})
	if err != .None || out.reject != .None {
		s.keyboard_focus = prev_kf
		return out, err
	}
	if s.st.focus.kind == .None {
		s.keyboard_focus = false
	}
	if s.keyboard_focus != prev_kf && !out.changed {
		if ce := stage_and_commit(s, s.st, &s.src, s.reason); ce != .None {
			s.keyboard_focus = prev_kf
			return {}, ce
		}
		out.changed = true
	}
	return out, err
}

// Logical size, scale and the actual drawable pixel extent must agree
// exactly: integral points, scale 1 or 2, pixels = points * scale.
on_resize :: proc(s: ^Scene, w, h, scale: f64, pixel_w, pixel_h: int) -> (Outcome, Error) {
	if s == nil || !s.initialized {
		return {}, .Closed
	}
	bad := Outcome {
		reject = .Invalid,
	}
	if !finite(w) || !finite(h) || !finite(scale) {
		return bad, .None
	}
	if w != math.floor(w) || h != math.floor(h) || w < 1 || h < 1 || w > dst.MAX_EXTENT || h > dst.MAX_EXTENT {
		return bad, .None
	}
	if scale != 1 && scale != 2 {
		return bad, .None
	}
	if f64(pixel_w) != w * scale || f64(pixel_h) != h * scale {
		return bad, .None
	}
	return dispatch(s, dst.Event{kind = .Resize, w = i64(w), h = i64(h), scale = i64(scale)})
}

on_active :: proc(s: ^Scene, active: bool) -> (Outcome, Error) {
	return dispatch(s, dst.Event{kind = .Activate, flag = active})
}

// ------------------------------------------------------------- observation

view :: proc(s: ^Scene) -> View {
	if s == nil || !s.initialized {
		return {}
	}
	return View{commands = ui.window_commands(&s.win), labels = s.labels[:]}
}

observe :: proc(s: ^Scene) -> Observation {
	info := source_info(&s.src)
	mx, my := dst.max_offsets(s.st, info)
	return Observation {
		state = s.st,
		mode = dst.mode_of(s.st, info),
		detail_day = dst.detail_day(s.st),
		max_sx = mx,
		max_sy = my,
		providers = len(s.src.catalog),
	}
}

catalog :: proc(s: ^Scene) -> []string {
	return s.src.catalog
}

// Read-only aggregate of one (range, provider) view; provider 0 is All.
query_view :: proc(s: ^Scene, r: dst.Range, p: i64) -> (^View_Data, bool) {
	P := len(s.src.catalog)
	if s.src.views == nil || p < 0 || p > i64(P) {
		return nil, false
	}
	return &s.src.views[view_index(P, r, p)], true
}

// Lend the committed window to bridge.project with caller-provided storage.
project :: proc(s: ^Scene, quads: []gpu.Quad) -> (int, bridge.Project_Error) {
	if s == nil || !s.initialized || s.busy {
		return 0, .Closed
	}
	return bridge.project(&s.win, quads)
}

// A visible interior point for a semantic target in the committed frame, such
// that picking there returns the target. Used by the replay consumer.
find_target_point :: proc(s: ^Scene, t: dst.Target) -> (x, y: f64, ok: bool) {
	if t.kind == .None {
		return -1, -1, true
	}
	for c in ui.window_commands(&s.win) {
		if c.kind != .Target || target_of_id(s, c.id) != t || c.clip.empty {
			continue
		}
		rb, rok := ui.rect_bounds(c.rect)
		if !rok {
			continue
		}
		x0 := max(rb.x0, c.clip.b.x0, 0)
		y0 := max(rb.y0, c.clip.b.y0, 0)
		x1 := min(rb.x1, c.clip.b.x1, f32(s.st.vp.w))
		y1 := min(rb.y1, c.clip.b.y1, f32(s.st.vp.h))
		if !(x1 > x0 && y1 > y0) {
			continue
		}
		px := f64(math.floor(f64(x0 + x1) / 2))
		py := f64(math.floor(f64(y0 + y1) / 2))
		r, e := pick(s, px, py)
		if e == .None && r.kind == .Target && r.id == c.id {
			return px, py, true
		}
	}
	return 0, 0, false
}
