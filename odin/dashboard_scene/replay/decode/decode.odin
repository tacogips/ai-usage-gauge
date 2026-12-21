package decode

// Strict decoding of the dashboard_scene Quint model's ITF states into the
// production state package's types, for the headless and the scene replay
// runners. Every missing field, wrong type, unknown operation or enum value
// is a hard error with the field name. Nothing here applies a transition.

import "core:fmt"
import dst "../../state"
import qo "../../../../vendor/gekko/vendor/raven/quint-odin"

Step :: struct {
	op:        string,
	vp, sc:    i64,
	flag:      bool,
	status:    string,
	pk:        string,
	target:    dst.Target,
	qx, qy:    i64,
	doc:       bool,
	plot:      bool,
	key:       string,
	ok:        bool,
	reject:    string,
	quit:      bool,
	state:     dst.State, // expected state after the step
	mode:      string, // expected observations
	detail:    i64,
	max_sx:    i64,
	max_sy:    i64,
}

// Presets of the model: logical size per preset index.
preset_size :: proc(vp: i64) -> (w, h: i64, ok: bool) {
	switch vp {
	case 0:
		return 319, 200, true
	case 1:
		return 320, 200, true
	case 2:
		return 1024, 760, true
	}
	return 0, 0, false
}

// ----------------------------------------------------------------- fields

@(private)
rec_field :: proc(r: qo.Record, name: string) -> (qo.Value, string) {
	v, ok := qo.record_get(r, name)
	if !ok {
		return nil, fmt.tprintf("missing field %s", name)
	}
	return v, ""
}

@(private)
int_field :: proc(r: qo.Record, name: string) -> (n: i64, err: string) {
	v, v_err := rec_field(r, name)
	if v_err != "" {
		err = v_err
		return
	}
	x, e := qo.expect_int(v, i64)
	if e != nil {
		return 0, fmt.tprintf("field %s is not an i64", name)
	}
	return x, ""
}

@(private)
str_field :: proc(r: qo.Record, name: string) -> (s: string, err: string) {
	v, v_err := rec_field(r, name)
	if v_err != "" {
		err = v_err
		return
	}
	x, e := qo.expect_string(v)
	if e != nil {
		return "", fmt.tprintf("field %s is not a string", name)
	}
	return x, ""
}

@(private)
bool_field :: proc(r: qo.Record, name: string) -> (b: bool, err: string) {
	v, v_err := rec_field(r, name)
	if v_err != "" {
		err = v_err
		return
	}
	x, e := qo.expect_bool(v)
	if e != nil {
		return false, fmt.tprintf("field %s is not a bool", name)
	}
	return x, ""
}

@(private)
rec_of :: proc(r: qo.Record, name: string) -> (out: qo.Record, err: string) {
	v, v_err := rec_field(r, name)
	if v_err != "" {
		err = v_err
		return
	}
	x, e := qo.expect_record(v)
	if e != nil {
		return nil, fmt.tprintf("field %s is not a record", name)
	}
	return x, ""
}

@(private)
exact_fields :: proc(r: qo.Record, names: []string, what: string) -> string {
	if len(r) != len(names) {
		return fmt.tprintf("%s has %d fields, want %d", what, len(r), len(names))
	}
	for n in names {
		if _, ok := qo.record_get(r, n); !ok {
			return fmt.tprintf("%s lacks field %s", what, n)
		}
	}
	return ""
}

// ------------------------------------------------------------------ types

target_of :: proc(r: qo.Record) -> (t: dst.Target, err: string) {
	if e := exact_fields(r, {"k", "i", "m"}, "target"); e != "" {
		return {}, e
	}
	k, k_err := str_field(r, "k")
	if k_err != "" {
		err = k_err
		return
	}
	i, i_err := int_field(r, "i")
	if i_err != "" {
		err = i_err
		return
	}
	m, m_err := int_field(r, "m")
	if m_err != "" {
		err = m_err
		return
	}
	if m != 0 && m != 1 {
		return {}, fmt.tprintf("target metric %d", m)
	}
	t.index = i
	t.metric = dst.Metric(m)
	switch k {
	case "None":
		t.kind = .None
	case "Range":
		t.kind = .Range
	case "Provider":
		t.kind = .Provider
	case "Day":
		t.kind = .Day
	case:
		return {}, fmt.tprintf("unknown target kind %q", k)
	}
	return t, ""
}

state_of :: proc(r: qo.Record) -> (s: dst.State, err: string) {
	names := [?]string {
		"status", "vp", "scale", "active", "range", "prov", "fk", "fi", "hover", "press",
		"pin", "cursor", "sx", "sy", "rx", "ry", "gen",
	}
	if e := exact_fields(r, names[:], "state"); e != "" {
		return {}, e
	}
	status, status_err := str_field(r, "status")
	if status_err != "" {
		err = status_err
		return
	}
	switch status {
	case "Loading":
		s.status = .Loading
	case "Error":
		s.status = .Error
	case "Ready":
		s.status = .Ready
	case:
		return {}, fmt.tprintf("unknown status %q", status)
	}
	vp, vp_err := int_field(r, "vp")
	if vp_err != "" {
		err = vp_err
		return
	}
	w, h, ok := preset_size(vp)
	if !ok {
		return {}, fmt.tprintf("unknown viewport preset %d", vp)
	}
	sc, sc_err := int_field(r, "scale")
	if sc_err != "" {
		err = sc_err
		return
	}
	s.vp = dst.Viewport{w, h, sc}
	s.active, err = bool_field(r, "active")
	if err != "" {
		return
	}
	rg, rg_err := int_field(r, "range")
	if rg_err != "" {
		err = rg_err
		return
	}
	if rg < 0 || rg > 2 {
		return {}, fmt.tprintf("unknown range %d", rg)
	}
	s.range = dst.Range(rg)
	s.provider, err = int_field(r, "prov")
	if err != "" {
		return
	}
	fk, fk_err := str_field(r, "fk")
	if fk_err != "" {
		err = fk_err
		return
	}
	switch fk {
	case "None":
		s.focus.kind = .None
	case "Range":
		s.focus.kind = .Range
	case "Provider":
		s.focus.kind = .Provider
	case "Day":
		s.focus.kind = .Day
	case:
		return {}, fmt.tprintf("unknown focus kind %q", fk)
	}
	s.focus.index, err = int_field(r, "fi")
	if err != "" {
		return
	}
	hr, hr_err := rec_of(r, "hover")
	if hr_err != "" {
		err = hr_err
		return
	}
	s.hover, err = target_of(hr)
	if err != "" {
		return
	}
	pr, pr_err := rec_of(r, "press")
	if pr_err != "" {
		err = pr_err
		return
	}
	if e := exact_fields(pr, {"on", "t", "g"}, "press"); e != "" {
		return {}, e
	}
	s.press.valid, err = bool_field(pr, "on")
	if err != "" {
		return
	}
	pt, pt_err := rec_of(pr, "t")
	if pt_err != "" {
		err = pt_err
		return
	}
	s.press.target, err = target_of(pt)
	if err != "" {
		return
	}
	g, g_err := int_field(pr, "g")
	if g_err != "" {
		err = g_err
		return
	}
	if g < 0 {
		return {}, "negative press generation"
	}
	s.press.generation = u64(g)
	s.pin, err = int_field(r, "pin")
	if err != "" {
		return
	}
	s.cursor, err = int_field(r, "cursor")
	if err != "" {
		return
	}
	s.sx, err = int_field(r, "sx")
	if err != "" {
		return
	}
	s.sy, err = int_field(r, "sy")
	if err != "" {
		return
	}
	s.rx, err = int_field(r, "rx")
	if err != "" {
		return
	}
	s.ry, err = int_field(r, "ry")
	if err != "" {
		return
	}
	gen, gen_err := int_field(r, "gen")
	if gen_err != "" {
		err = gen_err
		return
	}
	if gen < 0 {
		return {}, "negative generation"
	}
	s.generation = u64(gen)
	return s, ""
}

// One post-state of the trace as a replayable step.
step_of :: proc(state: qo.Record, ev: qo.Record, obs: qo.Record) -> (st: Step, err: string) {
	names := [?]string {
		"op", "pk", "tk", "ti", "tm", "qx", "qy", "doc", "plot", "key", "st", "vp", "sc", "flag",
		"ok", "reject", "quit",
	}
	if e := exact_fields(ev, names[:], "event"); e != "" {
		return {}, e
	}
	st.op, err = str_field(ev, "op")
	if err != "" {
		return
	}
	switch st.op {
	case "init", "resize", "active", "status", "source", "pointer", "wheel", "key":
	case:
		return {}, fmt.tprintf("unknown operation %q", st.op)
	}
	st.pk, err = str_field(ev, "pk")
	if err != "" {
		return
	}
	tk, tk_err := str_field(ev, "tk")
	if tk_err != "" {
		err = tk_err
		return
	}
	ti, ti_err := int_field(ev, "ti")
	if ti_err != "" {
		err = ti_err
		return
	}
	tm, tm_err := int_field(ev, "tm")
	if tm_err != "" {
		err = tm_err
		return
	}
	if st.op == "pointer" {
		switch tk {
		case "None":
			st.target.kind = .None
		case "Range":
			st.target.kind = .Range
		case "Provider":
			st.target.kind = .Provider
		case "Day":
			st.target.kind = .Day
		case:
			return {}, fmt.tprintf("unknown target kind %q", tk)
		}
		st.target.index = ti
		st.target.metric = dst.Metric(tm) if tm == 0 || tm == 1 else .Cost
		if tm != 0 && tm != 1 {
			return {}, "target metric out of range"
		}
	}
	st.qx, err = int_field(ev, "qx")
	if err != "" {
		return
	}
	st.qy, err = int_field(ev, "qy")
	if err != "" {
		return
	}
	st.doc, err = bool_field(ev, "doc")
	if err != "" {
		return
	}
	st.plot, err = bool_field(ev, "plot")
	if err != "" {
		return
	}
	st.key, err = str_field(ev, "key")
	if err != "" {
		return
	}
	st.status, err = str_field(ev, "st")
	if err != "" {
		return
	}
	st.vp, err = int_field(ev, "vp")
	if err != "" {
		return
	}
	st.sc, err = int_field(ev, "sc")
	if err != "" {
		return
	}
	st.flag, err = bool_field(ev, "flag")
	if err != "" {
		return
	}
	st.ok, err = bool_field(ev, "ok")
	if err != "" {
		return
	}
	st.reject, err = str_field(ev, "reject")
	if err != "" {
		return
	}
	st.quit, err = bool_field(ev, "quit")
	if err != "" {
		return
	}
	st.state, err = state_of(state)
	if err != "" {
		return
	}
	if e := exact_fields(obs, {"mode", "detail", "mx", "my"}, "observation"); e != "" {
		return {}, e
	}
	st.mode, err = str_field(obs, "mode")
	if err != "" {
		return
	}
	st.detail, err = int_field(obs, "detail")
	if err != "" {
		return
	}
	st.max_sx, err = int_field(obs, "mx")
	if err != "" {
		return
	}
	st.max_sy, err = int_field(obs, "my")
	if err != "" {
		return
	}
	return st, ""
}

// ------------------------------------------------------------- operations

pointer_kind :: proc(name: string) -> (dst.Pointer_Kind, bool) {
	switch name {
	case "Enter":
		return .Enter, true
	case "Move":
		return .Move, true
	case "Drag":
		return .Drag, true
	case "Leave":
		return .Leave, true
	case "Down":
		return .Down, true
	case "Up":
		return .Up, true
	}
	return .Enter, false
}

key_action :: proc(name: string) -> (dst.Key_Action, bool) {
	switch name {
	case "None":
		return .None, true
	case "Tab":
		return .Tab, true
	case "Shift_Tab":
		return .Shift_Tab, true
	case "Left":
		return .Left, true
	case "Right":
		return .Right, true
	case "Home":
		return .Home, true
	case "End":
		return .End, true
	case "Page_Up":
		return .Page_Up, true
	case "Page_Down":
		return .Page_Down, true
	case "Activate":
		return .Activate, true
	case "Escape":
		return .Escape, true
	case "Quit":
		return .Quit, true
	}
	return .None, false
}

status_of :: proc(name: string) -> (dst.Status, bool) {
	switch name {
	case "Loading":
		return .Loading, true
	case "Error":
		return .Error, true
	case "Ready":
		return .Ready, true
	}
	return .Loading, false
}

reject_name :: proc(r: dst.Reject) -> string {
	switch r {
	case .None:
		return ""
	case .Invalid:
		return "Invalid"
	case .Disabled:
		return "Disabled"
	case .Ignored:
		return "Ignored"
	case .Exhausted:
		return "Exhausted"
	}
	return "?"
}

mode_name :: proc(m: dst.Mode) -> string {
	switch m {
	case .Undersized:
		return "Undersized"
	case .Loading:
		return "Loading"
	case .Error:
		return "Error"
	case .Empty:
		return "Empty"
	case .Normal:
		return "Normal"
	}
	return "?"
}

// The reducer event for a decoded step.
event_of :: proc(st: Step) -> (ev: dst.Event, err: string) {
	switch st.op {
	case "resize":
		w, h, ok := preset_size(st.vp)
		if !ok {
			w, h = 0, 0 // an invalid preset is an unrepresentable extent
		}
		return dst.Event{kind = .Resize, w = w, h = h, scale = st.sc}, ""
	case "active":
		return dst.Event{kind = .Activate, flag = st.flag}, ""
	case "status":
		s, ok := status_of(st.status)
		if !ok {
			return {}, fmt.tprintf("unknown status %q", st.status)
		}
		return dst.Event{kind = .Status, status = s}, ""
	case "source":
		return dst.Event{kind = .Source}, ""
	case "pointer":
		pk, ok := pointer_kind(st.pk)
		if !ok {
			return {}, fmt.tprintf("unknown pointer kind %q", st.pk)
		}
		return dst.Event{kind = .Pointer, pk = pk, target = st.target}, ""
	case "wheel":
		return dst.Event{kind = .Wheel, qx = st.qx, qy = st.qy, over_doc = st.doc, over_plot = st.plot}, ""
	case "key":
		k, ok := key_action(st.key)
		if !ok {
			return {}, fmt.tprintf("unknown key %q", st.key)
		}
		return dst.Event{kind = .Key, key = k}, ""
	}
	return {}, fmt.tprintf("operation %q has no event", st.op)
}

// ------------------------------------------------------------- comparison

// First differing field of two states, or "".
diff_state :: proc(got, want: dst.State) -> string {
	if got.status != want.status {
		return fmt.tprintf("status got %v want %v", got.status, want.status)
	}
	if got.vp != want.vp {
		return fmt.tprintf("viewport got %v want %v", got.vp, want.vp)
	}
	if got.active != want.active {
		return fmt.tprintf("active got %v want %v", got.active, want.active)
	}
	if got.range != want.range {
		return fmt.tprintf("range got %v want %v", got.range, want.range)
	}
	if got.provider != want.provider {
		return fmt.tprintf("provider got %v want %v", got.provider, want.provider)
	}
	if got.focus != want.focus {
		return fmt.tprintf("focus got %v want %v", got.focus, want.focus)
	}
	if got.hover != want.hover {
		return fmt.tprintf("hover got %v want %v", got.hover, want.hover)
	}
	if got.press != want.press {
		return fmt.tprintf("press got %v want %v", got.press, want.press)
	}
	if got.pin != want.pin {
		return fmt.tprintf("pin got %v want %v", got.pin, want.pin)
	}
	if got.cursor != want.cursor {
		return fmt.tprintf("cursor got %v want %v", got.cursor, want.cursor)
	}
	if got.sx != want.sx {
		return fmt.tprintf("sx got %v want %v", got.sx, want.sx)
	}
	if got.sy != want.sy {
		return fmt.tprintf("sy got %v want %v", got.sy, want.sy)
	}
	if got.rx != want.rx {
		return fmt.tprintf("rx got %v want %v", got.rx, want.rx)
	}
	if got.ry != want.ry {
		return fmt.tprintf("ry got %v want %v", got.ry, want.ry)
	}
	if got.generation != want.generation {
		return fmt.tprintf("generation got %v want %v", got.generation, want.generation)
	}
	return ""
}

// Compare the model's literal layout facts with the production layout.
check_layout :: proc(r: qo.Record) -> string {
	names := [?]string {
		"c1", "c2", "pw1", "pw2", "py0_1", "py0_2", "py1_1", "py1_2", "pry0_1", "pry1_1", "pry2_1",
		"pry0_2", "pry1_2", "pry2_2", "my1", "my2", "mx7_1", "mx30_1", "mx7_2", "mx30_2", "rgy_1",
		"rgy_2",
	}
	if e := exact_fields(r, names[:], "layout"); e != "" {
		return e
	}
	l1, ok1 := dst.layout_compute(320, 200, 2)
	l2, ok2 := dst.layout_compute(1024, 760, 2)
	if !ok1 || !ok2 {
		return "production layout unavailable"
	}
	want := [?]i64 {
		l1.content_h, l2.content_h, l1.plot[0].w, l2.plot[0].w, l1.plot[0].y, l2.plot[0].y,
		l1.plot[1].y, l2.plot[1].y, dst.provider_slot(l1, 0).y, dst.provider_slot(l1, 1).y,
		dst.provider_slot(l1, 2).y, dst.provider_slot(l2, 0).y, dst.provider_slot(l2, 1).y,
		dst.provider_slot(l2, 2).y, dst.max_scroll_y(l1), dst.max_scroll_y(l2),
		dst.max_scroll_x(l1, 7), dst.max_scroll_x(l1, 30), dst.max_scroll_x(l2, 7),
		dst.max_scroll_x(l2, 30), dst.range_slot(l1, 0).y, dst.range_slot(l2, 0).y,
	}
	for n, i in names {
		got, e := int_field(r, n)
		if e != "" {
			return e
		}
		if got != want[i] {
			return fmt.tprintf("layout %s: model %d, production %d", n, got, want[i])
		}
	}
	return ""
}

// The acceptance-fixture source information shared by every replay.
FIXTURE_EMPTY := [9]bool{false, true, false, false, false, false, false, false, false}

fixture_source :: proc() -> dst.Source {
	return dst.Source{providers = 2, empty = FIXTURE_EMPTY[:]}
}

// Split a decoded trace state into its variable records.
parts_of :: proc(state: qo.Value) -> (st, ev, obs, lay: qo.Record, err: string) {
	rec, e := qo.expect_record(state)
	if e != nil {
		return nil, nil, nil, nil, "state is not a record"
	}
	if e2 := exact_fields(rec, {"st", "prev", "ev", "obs", "lay"}, "trace state"); e2 != "" {
		// the TLC wrappers add a step counter
		if e3 := exact_fields(rec, {"st", "prev", "ev", "obs", "lay", "steps"}, "trace state"); e3 != "" {
			return nil, nil, nil, nil, e2
		}
	}
	st, err = rec_of(rec, "st")
	if err != "" {
		return
	}
	ev, err = rec_of(rec, "ev")
	if err != "" {
		return
	}
	obs, err = rec_of(rec, "obs")
	if err != "" {
		return
	}
	lay, err = rec_of(rec, "lay")
	if err != "" {
		return
	}
	return st, ev, obs, lay, ""
}
