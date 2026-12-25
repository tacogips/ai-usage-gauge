package dashboard_state

import po "../panel_order"
import cp "../chart_pan"

// Production reducer for the usage overview. The scene resolves pointer
// coordinates to a semantic Target (via ui.window_pick) and this reducer owns
// every state transition. dispatch is atomic: a rejected event leaves the
// state untouched. See design.md "Transitions and correspondence".

Status :: enum u8 {
	Loading,
	Error,
	Ready,
}

Range :: enum u8 {
	Today,
	Days7,
	Days30,
}

Metric :: enum u8 {
	Cost,
	Tokens,
}

Target_Kind :: enum u8 {
	None,
	Range,
	Provider,
	Day,
}

// Semantic identity of a target. Day targets name the displayed day index
// (0 = oldest displayed) and the chart; others carry metric = .Cost.
Target :: struct {
	kind:   Target_Kind,
	index:  i64,
	metric: Metric,
}

Focus_Kind :: enum u8 {
	None,
	Range,
	Provider,
	Day,
}

Focus :: struct {
	kind:  Focus_Kind,
	index: i64, // control index; unused for Day (the cursor is the position)
}

Press :: struct {
	valid:      bool,
	target:     Target,
	generation: u64,
}

Viewport :: struct {
	w, h, scale: i64,
}

State :: struct {
	chart: cp.State,
	away_from_end: bool,
	order: po.Order,
	drag: po.Gesture,
	resident: bool,
	sidebar_folded: bool,
	collapsed: Panel_Set,
	subscriptions: int,
	status:     Status,
	vp:         Viewport,
	active:     bool,
	range:      Range,
	provider:   i64, // 0 = All, k = catalog entry k
	focus:      Focus,
	hover:      Target, // only Day targets
	press:      Press,
	pin:        i64, // -1 none, else displayed day index
	cursor:     i64,
	sx, sy:     i64, // scroll offsets (history, document) in points
	rx, ry:     i64, // signed wheel residues in 1/256 pt
	generation: u64,
}

// Borrowed by dispatch. empty[range*(providers+1)+provider] reports a view
// with no contribution at all.
Source :: struct {
	providers: i64,
	empty:     []bool,
}

Mode :: enum u8 {
	Undersized,
	Loading,
	Error,
	Empty,
	Normal,
}

Pointer_Kind :: enum u8 {
	Enter,
	Move,
	Drag,
	Leave,
	Down,
	Up,
}

Key_Action :: enum u8 {
	None,
	Tab,
	Shift_Tab,
	Left,
	Right,
	Home,
	End,
	Page_Up,
	Page_Down,
	Activate,
	Escape,
	Quit,
}

Event_Kind :: enum u8 {
	Resize,
	Activate,
	Pointer,
	Wheel,
	Key,
	Status,
	Source,
}

Event :: struct {
	panel: po.Panel,
	side: po.Side,
	kind:      Event_Kind,
	w, h:      i64, // Resize
	scale:     i64,
	flag:      bool, // Activate
	pk:        Pointer_Kind, // Pointer
	target:    Target,
	qx, qy:    i64, // Wheel, 1/256 pt
	over_doc:  bool,
	over_plot: bool,
	shift: bool,
	key:       Key_Action, // Key
	status:    Status, // Status
}

Reject :: enum u8 {
	None,
	Invalid, // malformed operand: nothing changed
	Disabled, // the target set is disabled right now
	Ignored, // key or event has no meaning here
	Exhausted, // generation counter would wrap
}

Result :: struct {
	period: i64,
	reject: Reject,
	quit:   bool,
}

Mod :: enum u8 {
	Shift,
	Control,
	Option,
	Command,
}
Mods :: bit_set[Mod;u8]

// macOS virtual key codes.
KEY_TAB :: 48
KEY_RETURN :: 36
KEY_ENTER :: 76
KEY_SPACE :: 49
KEY_ESCAPE :: 53
KEY_LEFT :: 123
KEY_RIGHT :: 124
KEY_HOME :: 115
KEY_END :: 119
KEY_PAGE_UP :: 116
KEY_PAGE_DOWN :: 121
KEY_Q :: 12

// Host adapter: the key code and the already-stripped modifiers (Function,
// Numeric_Pad and Caps_Lock removed) to a semantic action. Repeats are honored
// only for movement and paging. Command+Q quits when not repeated; otherwise
// only no modifiers, or Shift alone with Tab, are handled.
key_action :: proc(code: u16, mods: Mods, repeat: bool) -> Key_Action {
	if .Command in mods {
		if code == KEY_Q && mods == {.Command} && !repeat {
			return .Quit
		}
		return .None
	}
	act := Key_Action.None
	if mods == {} {
		switch code {
		case KEY_TAB:
			act = .Tab
		case KEY_RETURN, KEY_ENTER, KEY_SPACE:
			act = .Activate
		case KEY_ESCAPE:
			act = .Escape
		case KEY_LEFT:
			act = .Left
		case KEY_RIGHT:
			act = .Right
		case KEY_HOME:
			act = .Home
		case KEY_END:
			act = .End
		case KEY_PAGE_UP:
			act = .Page_Up
		case KEY_PAGE_DOWN:
			act = .Page_Down
		}
	} else if mods == {.Shift} && code == KEY_TAB {
		act = .Shift_Tab
	}
	if repeat {
		#partial switch act {
		case .Left, .Right, .Home, .End, .Page_Up, .Page_Down:
		case:
			return .None
		}
	}
	return act
}

// ------------------------------------------------------------------ queries

init :: proc(vp: Viewport) -> (s: State, ok: bool) {
	if !metrics_valid(vp.w, vp.h, vp.scale) {
		return {}, false
	}
	s.status = .Loading
	s.vp = vp
	s.active = true
	s.range = .Days7
	s.pin = -1
	s.cursor = 6
	return s, true
}

view_empty :: proc(s: State, src: Source) -> bool {
	idx := int(s.range) * int(src.providers + 1) + int(s.provider)
	return idx < 0 || idx >= len(src.empty) || src.empty[idx]
}

mode_of :: proc(s: State, src: Source) -> Mode {
	if !size_ok(s.vp.w, s.vp.h) {
		return .Undersized
	}
	switch s.status {
	case .Loading:
		return .Loading
	case .Error:
		return .Error
	case .Ready:
	}
	return .Empty if view_empty(s, src) else .Normal
}

controls_on :: proc(s: State, src: Source) -> bool {
	m := mode_of(s, src)
	return s.active && (m == .Normal || m == .Empty)
}

history_on :: proc(s: State, src: Source) -> bool {
	return s.active && mode_of(s, src) == .Normal && .Charts not_in s.collapsed
}

scroll_on :: proc(s: State, src: Source) -> bool {
	return controls_on(s, src)
}

days :: proc(s: State) -> i64 {
	return days_in_range(s.range)
}

// Maximum offsets for the committed mode (independent of the active flag).
max_offsets :: proc(s: State, src: Source) -> (mx, my: i64) {
	m := mode_of(s, src)
	l, ok := layout_compute(s.vp.w, s.vp.h, visible_provider_count(s, src), s.resident, s.subscriptions, s.order, m == .Empty, s.sidebar_folded, s.collapsed)
	if !ok || (m != .Normal && m != .Empty) {
		return 0, 0
	}
	my = max_scroll_y(l)
	if m == .Normal {
		mx = max_scroll_x(l, days(s))
	}
	return mx, my
}

// Detail day: hover, then pin, then the cursor only on day focus, else latest.
detail_day :: proc(s: State) -> i64 {
	if s.hover.kind == .Day {
		return s.hover.index
	}
	if s.pin >= 0 {
		return s.pin
	}
	if s.focus.kind == .Day {
		return s.cursor
	}
	return days(s) - 1
}

// A target the pointer may currently reach: true for None.
target_eligible :: proc(s: State, src: Source, t: Target) -> bool {
	switch t.kind {
	case .None:
		return true
	case .Range:
		return controls_on(s, src) && t.index >= 0 && t.index < RANGES
	case .Provider:
		return controls_on(s, src) && t.index >= 0 && t.index <= src.providers
	case .Day:
		return history_on(s, src) && t.index >= 0 && t.index < days(s)
	}
	return false
}

@(private)
target_well_formed :: proc(src: Source, t: Target) -> bool {
	switch t.kind {
	case .None:
		return t.index == 0 && t.metric == .Cost
	case .Range:
		return t.index >= 0 && t.index < RANGES && t.metric == .Cost
	case .Provider:
		return t.index >= 0 && t.index <= src.providers && t.metric == .Cost
	case .Day:
		return t.index >= 0 && t.index < MAX_DAYS
	}
	return false
}

// -------------------------------------------------------------- transitions

@(private)
clamp_offsets :: proc(n: ^State, src: Source) {
	// Without a source there is no document to clamp against; keep the
	// remembered offsets for the view that returns after Loading or Error.
	if n.resident && n.status != .Ready && size_ok(n.vp.w, n.vp.h) {return}
	mx, my := max_offsets(n^, src)
	n.sx = mx if n.resident && !n.away_from_end else clamp(n.sx, 0, mx)
	n.sy = clamp(n.sy, 0, my)
}

@(private)
defaults :: proc(n: ^State, src: Source) {
	n.range = .Days7
	n.provider = 0
	n.focus = {}
	n.hover = {}
	n.press = {}
	n.pin = -1
	n.cursor = 6
	n.rx = 0
	n.ry = 0
	n.sy = 0
	n.sx = 0
	mx, _ := max_offsets(n^, src)
	n.sx = mx
	n.away_from_end = false
}

// True when provider index `p` (0 = All, 1..providers = catalog entry) is
// visible and selectable in the current range. Non-resident scenes keep
// every provider visible; resident scenes hide zero-usage entries.
provider_visible :: proc(s: State, src: Source, p: i64) -> bool {
	if p == 0 { return true }
	if p < 0 || p > src.providers { return false }
	if !s.resident { return true }
	idx := int(s.range) * int(src.providers + 1) + int(p)
	return idx >= 0 && idx < len(src.empty) && !src.empty[idx]
}

// Number of providers laid out in the sidebar (visible entries in resident
// mode; all catalog entries in non-resident mode).
visible_provider_count :: proc(s: State, src: Source) -> i64 {
	if !s.resident { return src.providers }
	count: i64 = 0
	for k in i64(1) ..= src.providers {
		if provider_visible(s, src, k) {
			count += 1
		}
	}
	return count
}

// Compact visual slot index (1-based) for a visible resident provider.
provider_visual_slot :: proc(s: State, src: Source, p: i64) -> i64 {
	if p <= 0 || !s.resident { return p }
	slot: i64 = 0
	for k in i64(1) ..= p {
		if provider_visible(s, src, k) {
			slot += 1
		}
	}
	return slot
}

@(private)
focus_rect :: proc(l: Layout, n: State, src: Source) -> (r: Rect_I, ok: bool) {
	switch n.focus.kind {
	case .None:
		return {}, false
	case .Range:
		return range_slot(l, n.focus.index), true
	case .Provider:
		return provider_slot(l, provider_visual_slot(n, src, n.focus.index)), true
	case .Day:
		return l.plot[0], true
	}
	return {}, false
}

// Smallest scroll that brings the focused item into the viewport.
@(private)
reveal :: proc(n: ^State, src: Source) {
	l, ok := layout_compute(n.vp.w, n.vp.h, visible_provider_count(n^, src), n.resident, n.subscriptions, n.order, mode_of(n^,src) == .Empty, n.sidebar_folded, n.collapsed)
	if !ok {
		return
	}
	r, has := focus_rect(l, n^, src)
	if !has {
		return
	}
	mx, my := max_offsets(n^, src)
	top := r.y
	bottom := r.y + r.h
	ny := n.sy
	if r.h >= l.h || top < ny {
		ny = top
	} else if bottom > ny + l.h {
		ny = bottom - l.h
	}
	ny = clamp(ny, 0, my)
	if ny != n.sy {
		n.sy = ny
		n.ry = 0
	}
	if n.focus.kind == .Day && mx > 0 {
		cn := days(n^)
		pw := l.plot[0].w
		hw := history_width(pw, cn, n.resident)
		a := col_edge(n.cursor, cn, hw)
		b := col_edge(n.cursor + 1, cn, hw)
		nx := n.sx
		if a < nx {
			nx = a
		} else if b > nx + pw {
			nx = b - pw
		}
		nx = clamp(nx, 0, mx)
		if nx != n.sx {
			n.sx = nx
			if n.resident {n.away_from_end = nx+1 < mx}
			n.rx = 0
		}
	}
}

// Shared by click and keyboard activation of a range or provider choice.
@(private)
select_filter :: proc(n: ^State, src: Source, kind: Target_Kind, index: i64) {
	changed := false
	if kind == .Range {
		changed = i64(n.range) != index
		n.focus = Focus{.Range, index}
		if changed {
			n.range = Range(index)
			if n.resident && n.provider > 0 && !provider_visible(n^, src, n.provider) {
				n.provider = 0
			}
		}
	} else {
		if !provider_visible(n^, src, index) {
			return
		}
		changed = n.provider != index
		n.focus = Focus{.Provider, index}
		if changed {
			n.provider = index
		}
	}
	if changed {
		n.pin = -1
		n.cursor = days(n^) - 1
		n.rx = 0
		n.ry = 0
		n.sy = 0
		n.sx = 0
		mx, _ := max_offsets(n^, src)
		n.sx = mx
		n.away_from_end = false
		reveal(n, src)
	}
}

@(private)
toggle_pin :: proc(n: ^State, index: i64) {
	n.pin = -1 if n.pin == index else index
}

@(private)
hover_of :: proc(t: Target) -> Target {
	return t if t.kind == .Day else Target{}
}

@(private)
chart_step :: proc(n: ^State, mx: i64, action: cp.Action, x: i64, y: i64 = 0, shift := false) -> i64 {
	pos := n.sx*256+n.rx
	next,period := cp.step(&n.chart,pos,mx*256,action,x,y,shift)
	n.away_from_end = mx*256-next > 256
	n.sx,n.rx = next/256,next%256
	return period
}

@(private)
apply :: proc(n: ^State, src: Source, ev: Event) -> (r: Result) {
	switch ev.kind {
	case .Resize:
		if !metrics_valid(ev.w, ev.h, ev.scale) {
			r.reject = .Invalid
			return
		}
		was_ok := size_ok(n.vp.w, n.vp.h)
		changed := n.vp != Viewport{ev.w, ev.h, ev.scale}
		n.vp = Viewport{ev.w, ev.h, ev.scale}
		if !size_ok(n.vp.w, n.vp.h) {
			n.focus = {}
			n.hover = {}
			n.press = {}
			n.sx, n.sy, n.rx, n.ry = 0, 0, 0, 0
		} else if !was_ok {
			n.focus = {}
			n.hover = {}
			n.press = {}
			n.sy = 0
			n.rx, n.ry = 0, 0
			mx, _ := max_offsets(n^, src)
			n.sx = mx
			n.away_from_end = false
		} else {
			if changed {
				n.rx, n.ry = 0, 0
			}
			clamp_offsets(n, src)
		}
	case .Activate:
		n.active = ev.flag
		if !ev.flag {
			n.drag = {}
			n.focus = {}
			n.rx, n.ry = 0, 0
		}
	case .Status:
		if ev.status == .Ready {
			r.reject = .Invalid
			return
		}
		n.status = ev.status
		if n.resident {
			// Loading and Error keep the user's range, provider, scroll and
			// pin so a refresh that recovers returns to the same view.
			n.focus, n.hover, n.press = {}, {}, {}
			n.rx, n.ry = 0, 0
		} else {
			defaults(n, src)
			n.sx, n.sy = 0, 0
		}
	case .Source:
		if src.providers < 0 || src.providers > MAX_PROVIDERS || i64(len(src.empty)) != RANGES * (src.providers + 1) {
			r.reject = .Invalid
			return
		}
		n.status = .Ready
		defaults(n, src)
	case .Pointer:
		if !target_well_formed(src, ev.target) {
			r.reject = .Invalid
			return
		}
		// Only panel headers accept an activating click. AppKit can deliver
		// it before the focus callback. Other controls still require focus.
		if n.resident && n.status == .Ready {
			if n.chart.held {
				switch ev.pk {
				case .Drag:
					mx, _ := max_offsets(n^,src)
					r.period = chart_step(n,mx,.Drag,ev.qx)
					return
				case .Leave,.Enter: return // the grab survives crossing the plot edge
				case .Up,.Move,.Down:
					n.chart = {}
					if ev.pk == .Up {return}
				}
			}
			if ev.pk == .Down && ev.over_plot && history_on(n^,src) {
				n.drag,n.press,n.hover = {},{},{}
				_,_ = cp.step(&n.chart,0,0,.Down,ev.qx)
				return
			}
			if ev.pk == .Down && ev.panel != .None {
				n.hover, n.press = {}, {}
				po.step(&n.order, &n.drag, .Down, ev.panel)
				return
			}
			if n.drag.source != .None {
				switch ev.pk {
				case .Drag: po.step(&n.order, &n.drag, .Drag, ev.panel, ev.side)
				case .Up:
					if po.step(&n.order, &n.drag, .Up, ev.panel, ev.side, visible_panels(n.subscriptions, mode_of(n^,src) == .Empty)) {clamp_offsets(n,src)}
				case .Leave:
					// AppKit continues tracking the button outside the view.
					// Discard only the old destination until the next hit test.
					n.drag.over,n.drag.side = .None,.Before
				case .Down: n.drag = {}
				case .Enter, .Move:
				}
				if ev.pk != .Down {return}
			}
		}
		t := ev.target
		if !target_eligible(n^, src, t) {
			t = Target{}
		}
		switch ev.pk {
		case .Enter, .Move, .Drag:
			n.hover = hover_of(t)
		case .Leave:
			n.hover = {}
			n.press = {}
		case .Down:
			n.hover = hover_of(t)
			n.press = Press{valid = t.kind != .None, target = t, generation = n.generation}
			if t.kind == .None {
				n.press = {}
			}
		case .Up:
			n.hover = hover_of(t)
			p := n.press
			n.press = {}
			if p.valid && t.kind != .None && p.target == t && p.generation == n.generation {
				switch t.kind {
				case .Range, .Provider:
					select_filter(n, src, t.kind, t.index)
				case .Day:
					n.focus = Focus{.Day, 0}
					n.cursor = t.index
					toggle_pin(n, t.index)
				case .None:
				}
			}
		}
	case .Wheel:
		if !scroll_on(n^, src) {
			r.reject = .Disabled
			return
		}
		mx, my := max_offsets(n^, src)
		doc := ev.over_doc
		plot := ev.over_plot && doc && history_on(n^, src)
		if !doc && !plot {
			r.reject = .Ignored
			return
		}
		page_dy := ev.qy
		if n.resident {
			if plot && mx > 0 && !n.chart.held {
				prev := n.sx*256+n.rx
				_ = chart_step(n,mx,.Wheel,ev.qx,ev.qy,ev.shift)
				page_dy = cp.page_delta(prev,n.sx*256+n.rx,ev.qy)
			}
		} else if plot {
			n.sx, n.rx = scroll_axis(n.sx, n.rx, ev.qx, mx)
		}
		if doc {
			n.sy, n.ry = scroll_axis(n.sy, n.ry, page_dy, my)
		}
		n.hover = {}
		n.press = {}
	case .Key:
		return apply_key(n, src, ev.key)
	}
	return
}

@(private)
apply_key :: proc(n: ^State, src: Source, act: Key_Action) -> (r: Result) {
	if act == .None {
		r.reject = .Ignored
		return
	}
	if act == .Quit {
		r.quit = true
		return
	}
	if !n.active || !controls_on(n^, src) {
		r.reject = .Disabled
		return
	}
	switch act {
	case .None, .Quit:
	case .Tab, .Shift_Tab:
		total := RANGES + src.providers + 1
		hist := history_on(n^, src)
		if hist {
			total += 1
		}
		cur: i64 = -1
		switch n.focus.kind {
		case .None:
		case .Range:
			cur = n.focus.index
		case .Provider:
			cur = RANGES + n.focus.index
		case .Day:
			cur = RANGES + src.providers + 1
		}
		next: i64
		step_dir: i64 = 1 if act == .Tab else -1
		if act == .Tab {
			next = 0 if cur < 0 else (cur + 1) % total
		} else {
			next = total - 1 if cur < 0 else (cur - 1 + total) % total
		}
		if n.resident {
			for _ in 0 ..< total {
				if next >= RANGES && next < RANGES + src.providers + 1 && !provider_visible(n^, src, next - RANGES) {
					next = (next + step_dir + total) % total
					continue
				}
				break
			}
		}
		switch {
		case next < RANGES:
			n.focus = Focus{.Range, next}
		case next < RANGES + src.providers + 1:
			n.focus = Focus{.Provider, next - RANGES}
		case:
			n.focus = Focus{.Day, 0}
		}
		n.hover = {}
		n.press = {}
		reveal(n, src)
	case .Left, .Right, .Home, .End:
		if n.resident && (act == .Left || act == .Right) {
			if n.focus.kind == .Range {
				step: i64 = -1 if act == .Left else 1
				next := (n.focus.index + step + RANGES) % RANGES
				select_filter(n, src, .Range, next)
				return
			}
			if n.focus.kind == .Provider {
				total := src.providers + 1
				step: i64 = -1 if act == .Left else 1
				next := (n.focus.index + step + total) % total
				for _ in 0 ..< total {
					if provider_visible(n^, src, next) { break }
					next = (next + step + total) % total
				}
				select_filter(n, src, .Provider, next)
				return
			}
		}
		if n.focus.kind != .Day || !history_on(n^, src) {
			r.reject = .Ignored
			return
		}
		last := days(n^) - 1
		switch act {
		case .Left:
			n.cursor = max(0, n.cursor - 1)
		case .Right:
			n.cursor = min(last, n.cursor + 1)
		case .Home:
			n.cursor = 0
		case .End:
			n.cursor = last
		case .None, .Quit, .Tab, .Shift_Tab, .Page_Up, .Page_Down, .Activate, .Escape:
		}
		n.hover = {}
		n.press = {}
		reveal(n, src)
	case .Activate:
		switch n.focus.kind {
		case .None:
			r.reject = .Ignored
		case .Range:
			select_filter(n, src, .Range, n.focus.index)
		case .Provider:
			select_filter(n, src, .Provider, n.focus.index)
		case .Day:
			toggle_pin(n, n.cursor)
		}
	case .Escape:
		n.hover = {}
		n.press = {}
		n.pin = -1
		n.chart = {}
	case .Page_Up, .Page_Down:
		_, my := max_offsets(n^, src)
		d := -n.vp.h if act == .Page_Up else n.vp.h
		n.sy = clamp(n.sy + d, 0, my)
		n.ry = 0
		n.hover = {}
		n.press = {}
	}
	return
}

// Everything that makes a previous hover or press meaningless.
@(private)
view_key :: proc(s: State) -> [8]i64 {
	return [8]i64{i64(s.status), s.vp.w, s.vp.h, s.vp.scale, i64(s.active), i64(s.range) * 8192 + s.provider, s.sx, s.sy}
}

// Atomically apply one event. A rejected event changes nothing. On success
// the generation advances exactly once when the source or status was
// replaced, or the view-affecting fields (metrics, activation, filter, scroll
// displacement) changed; hover and press are then cancelled.
dispatch :: proc(s: ^State, src: Source, ev: Event) -> Result {
	n := s^
	if ev.kind == .Wheel {
		po.step(&n.order,&n.drag,.Scroll,.None)
	} else if ev.kind != .Pointer && ev.kind != .Activate && ev.kind != .Resize {
		n.drag = {}
	}
	// The view-key check below cancels capture on focus loss or
	// viewport changes. Duplicate AppKit notifications preserve the grab.
	r := apply(&n, src, ev)
	if r.reject != .None {
		return r
	}
	bump := n.order != s.order || ev.kind == .Status || ev.kind == .Source || view_key(n) != view_key(s^)
	if bump {
		if s.generation == max(u64) {
			return Result{reject = .Exhausted}
		}
		if ev.kind != .Wheel && !(ev.kind == .Activate && ev.flag) {n.drag = {}}
		if ev.kind != .Wheel && (ev.kind != .Pointer || ev.pk != .Drag) {n.chart = {}}
		n.generation = s.generation + 1
		n.hover = {}
		n.press = {}
	}
	s^ = n
	return r
}
