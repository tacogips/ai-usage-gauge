package main

// ITF replay of model/dashboard_paint.qnt against the real production stack:
// real dashboard_scene scenes, a real dashboard_paint painter and real Metal
// capture. Only decoded operation inputs are applied; every expectation comes
// from the trace and is compared with an observation of production. Build with
// -define:DASHBOARD_PAINT_TEST_HOOKS=true -define:SCENE_PAINT_TEST_HOOKS=true.
//
// Usage: replay_paint <trace.itf.json>...
// Prints one coverage line per trace and "replay-paint ok" on success. Any
// divergence, malformed or empty trace exits 1 with the first differing step.

import "core:fmt"
import "core:mem"
import "core:os"
import dp ".."
import scene "../../dashboard_scene"
import uw "../../usage_windows"
import gp "../../../vendor/gekko/scene_paint"
import qo "../../../vendor/raven/quint-odin"

fail :: proc(path: string, step: int, msg: string) -> ! {
	fmt.eprintfln("replay-paint FAIL %s step %d: %s", path, step, msg)
	os.exit(1)
}

// ---- trace decoding ---------------------------------------------------------------

Scn :: struct {
	st:         string,
	w, h, sc:   i64,
}

Pn :: struct {
	live:       bool,
	mode:       string,
	mq, ml:     i64,
	owner:      string,
	seq:        i64,
	aw, ah, asc: i64,
	owns:       bool,
	pw, ph:     i64,
	caps:       i64,
}

Last :: struct {
	op, target, mode, fix, fault, serr, perr: string,
	lim, vp:                                  i64,
}

Snapshot :: struct {
	a, b: Scn,
	p:    Pn,
	l:    Last,
}

rec_of :: proc(r: qo.Record, name: string) -> (out: qo.Record, err: string) {
	v, ok := qo.record_get(r, name)
	if !ok {return nil, fmt.tprintf("missing record %s", name)}
	rr, e := qo.expect_record(v)
	if e != nil {return nil, fmt.tprintf("%s is not a record", name)}
	return rr, ""
}

i_of :: proc(r: qo.Record, name: string, err: ^string) -> i64 {
	v, ok := qo.record_get(r, name)
	if !ok {
		err^ = fmt.tprintf("missing field %s", name)
		return 0
	}
	x, e := qo.expect_int(v, i64)
	if e != nil {
		err^ = fmt.tprintf("field %s is not an int", name)
	}
	return x
}

s_of :: proc(r: qo.Record, name: string, err: ^string) -> string {
	v, ok := qo.record_get(r, name)
	if !ok {
		err^ = fmt.tprintf("missing field %s", name)
		return ""
	}
	x, e := qo.expect_string(v)
	if e != nil {
		err^ = fmt.tprintf("field %s is not a string", name)
	}
	return x
}

b_of :: proc(r: qo.Record, name: string, err: ^string) -> bool {
	v, ok := qo.record_get(r, name)
	if !ok {
		err^ = fmt.tprintf("missing field %s", name)
		return false
	}
	x, e := qo.expect_bool(v)
	if e != nil {
		err^ = fmt.tprintf("field %s is not a bool", name)
	}
	return x
}

decode :: proc(sv: qo.Value) -> (s: Snapshot, err: string) {
	top, e := qo.expect_record(sv)
	if e != nil {return {}, "state is not a record"}
	ar, ea := rec_of(top, "A")
	if ea != "" {return {}, ea}
	br, eb := rec_of(top, "B")
	if eb != "" {return {}, eb}
	pr, ep := rec_of(top, "P")
	if ep != "" {return {}, ep}
	lr, el := rec_of(top, "L")
	if el != "" {return {}, el}
	for pair in ([2]struct {
			r: qo.Record,
			o: ^Scn,
		}{{ar, &s.a}, {br, &s.b}}) {
		pair.o.st = s_of(pair.r, "st", &err)
		pair.o.w = i_of(pair.r, "w", &err)
		pair.o.h = i_of(pair.r, "h", &err)
		pair.o.sc = i_of(pair.r, "sc", &err)
	}
	s.p = Pn {
		live  = b_of(pr, "live", &err),
		mode  = s_of(pr, "mode", &err),
		mq    = i_of(pr, "mq", &err),
		ml    = i_of(pr, "ml", &err),
		owner = s_of(pr, "owner", &err),
		seq   = i_of(pr, "seq", &err),
		aw    = i_of(pr, "aw", &err),
		ah    = i_of(pr, "ah", &err),
		asc   = i_of(pr, "asc", &err),
		owns  = b_of(pr, "owns", &err),
		pw    = i_of(pr, "pw", &err),
		ph    = i_of(pr, "ph", &err),
		caps  = i_of(pr, "caps", &err),
	}
	s.l = Last {
		op     = s_of(lr, "op", &err),
		target = s_of(lr, "target", &err),
		mode   = s_of(lr, "mode", &err),
		fix    = s_of(lr, "fix", &err),
		fault  = s_of(lr, "fault", &err),
		serr   = s_of(lr, "serr", &err),
		perr   = s_of(lr, "perr", &err),
		lim    = i_of(lr, "lim", &err),
		vp     = i_of(lr, "vp", &err),
	}
	return s, err
}

// ---- real world -----------------------------------------------------------------------

Fault :: struct {
	backing: mem.Allocator,
	count:   int,
	arm_at:  int, // fail the allocation with this ordinal (0 = disarmed)
	fired:   int,
}

fault_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_ptr: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	f := (^Fault)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.count += 1
		if f.arm_at != 0 && f.count == f.arm_at {
			f.arm_at = 0
			f.fired += 1
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_ptr, old_size, loc)
}

Fixture :: struct {
	days:     []uw.DayBoundary,
	offsets:  []uw.OffsetSegment,
	sessions: []uw.SessionRecord,
}

fixture_make :: proc(populated: bool, with_offsets: bool) -> Fixture {
	f: Fixture
	f.days = make([]uw.DayBoundary, 30)
	for i in 0 ..< 30 {
		d := uw.Date{2026, 3, u8(2 + i)}
		start := uw.date_ordinal(d) * 86400
		f.days[i] = uw.DayBoundary{d, uw.Instant{secs = start}, uw.Instant{secs = start + 86400}}
	}
	if with_offsets {
		f.offsets = make([]uw.OffsetSegment, 1)
		f.offsets[0] = uw.OffsetSegment{f.days[0].start, f.days[29].end, 0}
	}
	if populated {
		f.sessions = make([]uw.SessionRecord, 4)
		for i in 0 ..< 4 {
			cost, _ := uw.decimal_parse("1.50")
			ord := uw.date_ordinal(uw.Date{2026, 3, u8(25 + 2 * i)})
			f.sessions[i] = uw.SessionRecord {
				timestamp = uw.Instant{secs = ord * 86400 + 7200},
				agent = "日本語プロバイダ" if i % 2 == 0 else "claude",
				model = "モデル",
				cost = cost,
				input_tokens = 1000 * u64(i + 1),
				output_tokens = 200,
				quality = .Timestamped,
				machine = "local",
			}
		}
	}
	return f
}

fixture_destroy :: proc(f: ^Fixture) {
	delete(f.days)
	delete(f.offsets)
	delete(f.sessions)
	f^ = {}
}

input_of :: proc(f: Fixture) -> scene.Source_Input {
	return scene.Source_Input{table = uw.DayTable{days = f.days}, offsets = f.offsets, sessions = f.sessions, end = f.days[29].end}
}

World :: struct {
	a, b:     scene.Scene,
	fa, fb:   Fault,
	painter:  dp.Painter,
	px:       gp.Pixels, // owned output, independent of the painter
	px_ref:   []byte, // expected bytes of the owned output, captured separately
	rejected: int,
}

scene_of :: proc(w: ^World, t: string) -> ^scene.Scene {
	return &w.a if t == "A" else &w.b
}

fault_of :: proc(w: ^World, t: string) -> ^Fault {
	return &w.fa if t == "A" else &w.fb
}

// Independent reference: a fresh painter, same committed scene, separate allocation.
reference :: proc(s: ^scene.Scene) -> (bytes: []byte, ok: bool) {
	p: dp.Painter
	if dp.init(&p, .Capture, gp.Config{max_quads = 8192, max_labels = 8192}) != .None {
		return nil, false
	}
	defer dp.destroy(&p)
	px, err := dp.capture(&p, s)
	defer gp.release(&px)
	if err != .None {
		return nil, false
	}
	out := make([]byte, len(px.data))
	copy(out, px.data)
	return out, true
}

name_of :: proc(v: $T) -> string {
	return fmt.tprintf("%v", v)
}

Coverage :: struct {
	ops:      map[string]int,
	perrs:    map[string]int,
	serrs:    map[string]int,
	statuses: map[string]int,
	captured: int,
	released: int,
	gpu_faults: int,
}

apply :: proc(w: ^World, prev, cur: Snapshot, cov: ^Coverage) -> string {
	l := cur.l
	cov.ops[l.op] += 1
	switch l.op {
	case "init":
		mq, ml := 8192, 8192
		if l.lim == 1 {mq, ml = 0, 0}
		if l.lim == 2 {ml = 1}
		mode := dp.Mode.Capture if l.mode == "Capture" else dp.Mode.Window
		e := dp.init(&w.painter, mode, gp.Config{max_quads = mq, max_labels = ml})
		if name_of(e) != (l.perr if l.perr != "" else "None") {
			return fmt.tprintf("init: got %v want %s", e, l.perr)
		}
	case "destroy":
		dp.destroy(&w.painter)
	case "replace":
		s := scene_of(w, l.target)
		f := fault_of(w, l.target)
		e: scene.Error
		fx: Fixture
		switch l.fix {
		case "loading":
			e = scene.set_status(s, .Loading)
		case "error":
			e = scene.set_status(s, .Error, "取得に失敗しました")
		case "empty":
			fx = fixture_make(false, true)
			e = scene.replace_source(s, input_of(fx))
		case "march":
			fx = fixture_make(true, true)
			e = scene.replace_source(s, input_of(fx))
		case "badcal":
			fx = fixture_make(true, false) // no offsets: the calendar cannot be covered
			e = scene.replace_source(s, input_of(fx))
		case "alloc":
			fx = fixture_make(true, true)
			f.arm_at = f.count + 1
			e = scene.replace_source(s, input_of(fx))
			if f.fired != 1 {
				fixture_destroy(&fx)
				return "alloc: the injected fault was not consumed"
			}
			f.fired = 0
		case:
			return fmt.tprintf("unknown fixture %s", l.fix)
		}
		fixture_destroy(&fx)
		want := l.serr if l.serr != "" else "None"
		if name_of(e) != want {
			return fmt.tprintf("replace %s: got %v want %s", l.fix, e, want)
		}
		if e != .None {cov.serrs[l.serr] += 1}
	case "resize":
		s := scene_of(w, l.target)
		sc := f64(1 if l.vp == 0 else 2)
		out, e := scene.on_resize(s, 1024, 760, sc, int(1024 * sc), int(760 * sc))
		if e != .None || out.reject != .None {
			return fmt.tprintf("resize: %v %v", e, out.reject)
		}
	case "hover":
		s := scene_of(w, l.target)
		gen := scene.observe(s).state.generation
		x, y, found := scene.find_target_point(s, {kind = .Day, index = 3, metric = .Cost})
		if !found {x, y = -1, -1}
		_, e := scene.on_pointer(s, .Move, x, y)
		if e != .None {return fmt.tprintf("hover: %v", e)}
		if scene.observe(s).state.generation != gen {
			return "hover changed the reducer generation"
		}
	case "wheel":
		s := scene_of(w, l.target)
		_, e := scene.on_wheel(s, 512, 400, 0, 120, true)
		if e != .None {return fmt.tprintf("wheel: %v", e)}
	case "capture":
		s := scene_of(w, l.target)
		if l.fault == "Completion" {
			gp.hooks_arm(.Completion)
		}
		px, e := dp.capture(&w.painter, s)
		consumed := gp.hooks_armed() == .None
		gp.hooks_reset()
		if l.perr == "GPU" {
			if !consumed {
				gp.release(&px)
				return "GPU failure expected but the armed Completion fault was not consumed"
			}
			cov.gpu_faults += 1
		}
		want := l.perr if l.perr != "" else "None"
		if name_of(e) != want {
			gp.release(&px)
			return fmt.tprintf("capture: got %v want %s", e, want)
		}
		if e == .None {
			// Independent expected bytes, taken from a separate painter, retained until release.
			ref, rok := reference(s)
			if !rok {
				gp.release(&px)
				return "reference capture failed"
			}
			if string(ref) != string(px.data) {
				gp.release(&px)
				delete(ref)
				return "owned bytes differ from the reference capture"
			}
			w.px = px
			w.px_ref = ref
			cov.captured += 1
		} else {
			if px.data != nil {
				gp.release(&px)
				return "failed capture returned pixels"
			}
			cov.perrs[l.perr] += 1
		}
	case "release":
		gp.release(&w.px)
		delete(w.px_ref)
		w.px_ref = nil
		cov.released += 1
	case:
		return fmt.tprintf("unknown op %s", l.op)
	}
	return ""
}

// Compares the model's painter and scene view with production observations.
compare :: proc(w: ^World, cur: Snapshot) -> string {
	p := cur.p
	o := dp.observe(&w.painter, &w.a)
	if o.live != p.live {return fmt.tprintf("live: got %v want %v", o.live, p.live)}
	if p.live {
		want_mode := dp.Mode.Capture if p.mode == "Capture" else dp.Mode.Window
		if o.mode != want_mode {return fmt.tprintf("mode: got %v want %s", o.mode, p.mode)}
		if i64(o.max_quads) != p.mq || i64(o.max_labels) != p.ml {
			return fmt.tprintf("limits: got %d/%d want %d/%d", o.max_quads, o.max_labels, p.mq, p.ml)
		}
		if i64(o.sequence) != p.seq {return fmt.tprintf("sequence: got %d want %d", o.sequence, p.seq)}
		if o.width != p.aw || o.height != p.ah || o.scale != p.asc {
			return fmt.tprintf("extent: got %dx%d@%d want %dx%d@%d", o.width, o.height, o.scale, p.aw, p.ah, p.asc)
		}
		if !o.scratch_zero {return "scratch descriptors are not zero"}
		if o.attached {return "unexpected attached host"}
		// Owner identity: unique match against both live addresses.
		ma := dp.observe(&w.painter, &w.a).matches
		mb := dp.observe(&w.painter, &w.b).matches
		got := ""
		if ma && !mb {got = "A"}
		if mb && !ma {got = "B"}
		if ma && mb {return "owner matches both scenes"}
		if got != p.owner {return fmt.tprintf("owner: got %q want %q", got, p.owner)}
		g := dp.observe_gp(&w.painter)
		if !g.live {return "gekko painter not live"}
		// The renderer's own generation is the accepted sequence; its pixel extent
		// is the accepted viewport times its scale (zero before the first accept).
		if i64(g.generation) != p.seq {return fmt.tprintf("gekko generation: got %d want %d", g.generation, p.seq)}
		if i64(g.pixel_w) != p.aw * p.asc || i64(g.pixel_h) != p.ah * p.asc {
			return fmt.tprintf("gekko pixels: got %dx%d want %dx%d", g.pixel_w, g.pixel_h, p.aw * p.asc, p.ah * p.asc)
		}
		if i64(g.max_quads) != p.mq || i64(g.max_labels) != p.ml {return "gekko limits differ"}
		want_g := gp.Mode_Observed.Capture if p.mode == "Capture" else gp.Mode_Observed.Draw
		if p.seq != 0 && g.mode != want_g {return fmt.tprintf("gekko mode: got %v want %v", g.mode, want_g)}
	}
	if (w.px.data != nil) != p.owns {return fmt.tprintf("owns: got %v want %v", w.px.data != nil, p.owns)}
	if p.owns {
		if i64(w.px.width) != p.pw || i64(w.px.height) != p.ph {
			return fmt.tprintf("pixels: got %dx%d want %dx%d", w.px.width, w.px.height, p.pw, p.ph)
		}
		if w.px.stride != w.px.width * 4 || len(w.px.data) != w.px.stride * w.px.height {
			return "pixel stride or length"
		}
		if string(w.px.data) != string(w.px_ref) {
			return "owned bytes changed after capture"
		}
	}
	for t in ([2]string{"A", "B"}) {
		s := scene_of(w, t)
		m := cur.a if t == "A" else cur.b
		vp := scene.observe(s).state.vp
		if vp.w != m.w || vp.h != m.h || vp.scale != m.sc {
			return fmt.tprintf("scene %s viewport: got %v want %dx%d@%d", t, vp, m.w, m.h, m.sc)
		}
		got := fmt.tprintf("%v", scene.observe(s).mode)
		if got != m.st {return fmt.tprintf("scene %s mode: got %s want %s", t, got, m.st)}
	}
	// Gekko's armed fault is always consumed or cleared by the step that armed it.
	if gp.hooks_armed() != .None {return "an armed gekko fault survived the step"}
	return ""
}

// Replays every trace; returns the aggregate coverage the whole batch achieved.
replay_all :: proc() -> (captured, gpu_faults, released: int) {
	for path in os.args[1:] {
		tr: qo.Trace
		derr, oerr := qo.read_trace(&tr, path, context.allocator)
		if oerr != nil {fail(path, -1, fmt.tprintf("read: %v", oerr))}
		if derr != nil {fail(path, -1, fmt.tprintf("decode: %v", derr))}
		if len(tr.states) == 0 {fail(path, -1, "empty trace")}

		w: World
		w.fa = Fault {
			backing = context.allocator,
		}
		w.fb = Fault {
			backing = context.allocator,
		}
		aa := mem.Allocator {
			procedure = fault_proc,
			data      = &w.fa,
		}
		ab := mem.Allocator {
			procedure = fault_proc,
			data      = &w.fb,
		}
		if scene.init(&w.a, 1024, 760, 1, aa) != .None || scene.init(&w.b, 1024, 760, 1, ab) != .None {
			fail(path, 0, "scene init")
		}
		cov: Coverage
		prev: Snapshot
		for sv, i in tr.states {
			cur, derr2 := decode(sv)
			if derr2 != "" {fail(path, i, derr2)}
			if i == 0 {
				if cur.p.live || cur.p.owns {fail(path, 0, "initial painter must be dead with no pixels")}
			} else if msg := apply(&w, prev, cur, &cov); msg != "" {
				fail(path, i, msg)
			}
			if msg := compare(&w, cur); msg != "" {
				fail(path, i, msg)
			}
			cov.statuses[cur.a.st] += 1
			cov.statuses[cur.b.st] += 1
			prev = cur
		}
		// Teardown in reverse acquisition order, checked by the leak-reporting test allocator.
		gp.release(&w.px)
		delete(w.px_ref)
		dp.destroy(&w.painter)
		scene.destroy(&w.a)
		scene.destroy(&w.b)
		fmt.printfln("replay-paint %s states=%d captured=%d released=%d ops=%v perrs=%v serrs=%v statuses=%v", path, len(tr.states), cov.captured, cov.released, cov.ops, cov.perrs, cov.serrs, cov.statuses)
		delete(cov.ops)
		delete(cov.perrs)
		delete(cov.serrs)
		delete(cov.statuses)
		qo.destroy_trace(&tr)
		captured += cov.captured
		gpu_faults += cov.gpu_faults
		released += cov.released
	}
	return
}

main :: proc() {
	if len(os.args) < 2 {
		fmt.eprintln("usage: replay_paint <trace.itf.json>...")
		os.exit(2)
	}
	// A tracking allocator makes leak and bad-free reporting real for this executable.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)
	captured, gpu_faults, released := replay_all()
	bad := len(track.allocation_map) != 0 || len(track.bad_free_array) != 0
	for _, e in track.allocation_map {
		fmt.eprintfln("replay-paint: leak of %d bytes at %v", e.size, e.location)
	}
	for b in track.bad_free_array {
		fmt.eprintfln("replay-paint: bad free of %p at %v", b.memory, b.location)
	}
	mem.tracking_allocator_destroy(&track)
	if bad {os.exit(1)}
	// Aggregate coverage: a batch that never captured, released or injected a fault proves little.
	if len(os.args) > 6 && (captured == 0 || released == 0 || gpu_faults == 0) {
		fmt.eprintfln("replay-paint FAIL coverage: captured=%d released=%d gpu_faults=%d", captured, released, gpu_faults)
		os.exit(1)
	}
	fmt.printfln("replay-paint coverage captured=%d released=%d gpu_faults=%d", captured, released, gpu_faults)
	fmt.println("replay-paint ok")
}
