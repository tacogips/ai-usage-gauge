#+test
#+build darwin
package resident_app

// Ready-content admission bounds and semantic validation, pure and headless. Fixtures
// come from the smoke fixture builders; every allocation is tracked.

import "base:runtime"
import "core:mem"
import "core:testing"
import ds "../dashboard_scene"
import tm "../tray_model"
import uw "../usage_windows"
import win "gekko:window"

@(private = "file")
ready_ok :: proc(t: ^testing.T, s: ^Snapshot) {
	testing.expect_value(t, admit(s, context.allocator), Error.None)
}

@(private = "file")
bytes_of :: proc(n: int) -> string {
	b := make([]u8, n, context.temp_allocator)
	for i in 0 ..< n {
		b[i] = 'a'
	}
	return string(b)
}

@(test)
admit_ready_valid :: proc(t: ^testing.T) {
	f := fixture_make(1)
	defer fixture_destroy(&f)
	s := snapshot_for(f, 1, 10)
	ready_ok(t, &s)
}

@(test)
admit_ready_offset_bounds :: proc(t: ^testing.T) {
	f := fixture_make(1)
	defer fixture_destroy(&f)
	s := snapshot_for(f, 1, 10)
	span := f.days[29].end.secs - f.days[0].start.secs
	// 64 contiguous segments of equal length cover the table exactly.
	segs := make([]uw.OffsetSegment, MAX_OFFSETS, context.temp_allocator)
	chunk := span / MAX_OFFSETS
	for i in 0 ..< MAX_OFFSETS {
		start := f.days[0].start.secs + i64(i) * chunk
		end := start + chunk
		if i == MAX_OFFSETS - 1 {
			end = f.days[29].end.secs
		}
		segs[i] = uw.OffsetSegment{uw.Instant{secs = start}, uw.Instant{secs = end}, 0}
	}
	s.source.offsets = segs
	ready_ok(t, &s)
	s.source.offsets = make([]uw.OffsetSegment, MAX_OFFSETS + 1, context.temp_allocator)
	testing.expect_value(t, admit(&s, context.allocator), Error.Invalid_Snapshot)
	nil_data := runtime.Raw_Slice{data = nil, len = 1}
	s.source.offsets = transmute([]uw.OffsetSegment)nil_data
	testing.expect_value(t, admit(&s, context.allocator), Error.Invalid_Snapshot)
}

@(test)
admit_ready_session_bounds :: proc(t: ^testing.T) {
	f := fixture_make(1)
	defer fixture_destroy(&f)
	s := snapshot_for(f, 1, 10)
	rows := make([]uw.SessionRecord, MAX_SESSIONS, context.temp_allocator)
	for i in 0 ..< MAX_SESSIONS {
		rows[i] = f.sessions[0]
	}
	s.source.sessions = rows
	ready_ok(t, &s)
	s.source.sessions = make([]uw.SessionRecord, MAX_SESSIONS + 1, context.temp_allocator)
	testing.expect_value(t, admit(&s, context.allocator), Error.Invalid_Snapshot)
	nil_data := runtime.Raw_Slice{data = nil, len = 1}
	s.source.sessions = transmute([]uw.SessionRecord)nil_data
	testing.expect_value(t, admit(&s, context.allocator), Error.Invalid_Snapshot)
}

@(test)
admit_ready_session_string_bounds :: proc(t: ^testing.T) {
	f := fixture_make(1)
	defer fixture_destroy(&f)
	over := bytes_of(MAX_FIELD_BYTES + 1)
	for field in 0 ..< 5 {
		s := snapshot_for(f, 1, 10)
		rows := make([]uw.SessionRecord, 1, context.temp_allocator)
		rows[0] = f.sessions[0]
		s.source.sessions = rows
		ready_ok(t, &s)
		switch field {
		case 0:
			rows[0].agent = over
		case 1:
			rows[0].model = over
		case 2:
			rows[0].machine = over
		case 3:
			rows[0].directory = uw.OptString{present = true, value = over}
		case 4:
			rows[0].effort = uw.OptString{present = true, value = over}
		}
		testing.expect_value(t, admit(&s, context.allocator), Error.Invalid_Snapshot)
		// A nonzero length with nil data is refused before any byte is read.
		bad := runtime.Raw_String{data = nil, len = 1}
		nil_str := transmute(string)bad
		rows[0] = f.sessions[0]
		switch field {
		case 0:
			rows[0].agent = nil_str
		case 1:
			rows[0].model = nil_str
		case 2:
			rows[0].machine = nil_str
		case 3:
			rows[0].directory = uw.OptString{present = true, value = nil_str}
		case 4:
			rows[0].effort = uw.OptString{present = true, value = nil_str}
		}
		testing.expect_value(t, admit(&s, context.allocator), Error.Invalid_Snapshot)
	}
}

@(test)
admit_command_string_bounds :: proc(t: ^testing.T) {
	s := loading_snapshot()
	cmds := make([]tm.CommandReport, 1, context.temp_allocator)
	s.tray.commands = cmds
	cmds[0].label = bytes_of(MAX_LABEL_BYTES)
	cmds[0].default_command = bytes_of(MAX_LABEL_BYTES)
	cmds[0].configured_path = uw.OptString{present = true, value = bytes_of(MAX_PATH_BYTES)}
	testing.expect_value(t, admit(&s, context.allocator), Error.None)
	cmds[0].label = bytes_of(MAX_LABEL_BYTES + 1)
	testing.expect_value(t, admit(&s, context.allocator), Error.Invalid_Snapshot)
	cmds[0].label = bytes_of(MAX_LABEL_BYTES)
	cmds[0].default_command = bytes_of(MAX_LABEL_BYTES + 1)
	testing.expect_value(t, admit(&s, context.allocator), Error.Invalid_Snapshot)
	cmds[0].default_command = bytes_of(MAX_LABEL_BYTES)
	cmds[0].configured_path = uw.OptString{present = true, value = bytes_of(MAX_PATH_BYTES + 1)}
	testing.expect_value(t, admit(&s, context.allocator), Error.Invalid_Snapshot)
}

@(test)
admit_ready_semantic_failures :: proc(t: ^testing.T) {
	f := fixture_make(1)
	defer fixture_destroy(&f)
	// Broken calendar: the table end no longer matches the last day.
	s := snapshot_for(f, 1, 10)
	s.source.end = f.days[0].end
	testing.expect_value(t, admit(&s, context.allocator), Error.Invalid_Snapshot)
	// Non-monotonic offsets.
	s = snapshot_for(f, 1, 10)
	segs := make([]uw.OffsetSegment, 2, context.temp_allocator)
	segs[0] = uw.OffsetSegment{f.days[0].start, f.days[29].end, 0}
	segs[1] = uw.OffsetSegment{f.days[0].start, f.days[29].end, 0}
	s.source.offsets = segs
	testing.expect_value(t, admit(&s, context.allocator), Error.Invalid_Snapshot)
	// A session with an invalid single-line agent.
	s = snapshot_for(f, 1, 10)
	rows := make([]uw.SessionRecord, 1, context.temp_allocator)
	rows[0] = f.sessions[0]
	rows[0].agent = "a\nb"
	s.source.sessions = rows
	testing.expect_value(t, admit(&s, context.allocator), Error.Invalid_Snapshot)
}

@(test)
admit_ready_allocation_refusal :: proc(t: ^testing.T) {
	f := fixture_make(1)
	defer fixture_destroy(&f)
	s := snapshot_for(f, 1, 10)
	saw_allocation := false
	for n in 1 ..= 400 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		ref := Refusing {
			inner   = mem.tracking_allocator(&track),
			fail_at = n,
		}
		err := admit(&s, mem.Allocator{procedure = refusing_proc, data = &ref})
		if ref.refused == 0 {
			testing.expect_value(t, err, Error.None)
		} else {
			// A dependency may absorb a refused scratch growth through its own fallback;
			// any failure must map to Allocation and nothing may leak either way.
			testing.expectf(t, err == .None || err == .Allocation, "allocation %d: unexpected %v", n, err)
			if err == .Allocation {
				saw_allocation = true
			}
		}
		testing.expectf(t, len(track.allocation_map) == 0, "allocation %d: %d leaked blocks", n, len(track.allocation_map))
		mem.tracking_allocator_destroy(&track)
		if ref.refused == 0 {
			break
		}
	}
	testing.expect(t, saw_allocation, "no refused allocation was reported as Error.Allocation")
}

// ---- admitted-source handoff, sanitization and driver helpers --------------------------

@(test)
admit_source_builds_each_grouping_and_sanitizes_keys :: proc(t: ^testing.T) {
	f := fixture_make(1)
	defer fixture_destroy(&f)
	s := snapshot_for(f, 1, 10)
	rows := make([]uw.SessionRecord, len(f.sessions), context.temp_allocator)
	copy(rows, f.sessions)
	rows[0].model = "m\nx"
	rows[0].machine = "h\x7fz"
	s.source.sessions = rows
	for g in ds.Grouping {
		built, has, err := admit_source(&s, g, context.allocator)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, has && built.grouping == g)
		if has {
			for k in built.catalog {
				for r in k {
					testing.expect(t, r >= 0x20 && r != 0x7f)
				}
			}
			ds.source_destroy(&built)
		}
	}
	// The borrowed snapshot is never rewritten.
	testing.expect_value(t, s.source.sessions[0].model, "m\nx")
	testing.expect_value(t, s.source.sessions[0].machine, "h\x7fz")
	testing.expect_value(t, admit(&s, context.allocator), Error.None)
}

@(test)
apply_content_transfers_admitted_source_once_and_falls_back :: proc(t: ^testing.T) {
	f := fixture_make(1)
	defer fixture_destroy(&f)
	s := snapshot_for(f, 1, 10)
	sc := Scope{allocator = context.allocator, accepted = loading_snapshot()}
	a := content_attempt(t, &sc)
	if a == nil {return}
	defer release_attempt(&sc)
	defer drop_admitted_source(&sc)
	sc.accepted = s

	// Matching revision and grouping: consumed through replace_source_data.
	a.grouping = .Models
	built, has, err := admit_source(&s, .Models, context.allocator)
	if !testing.expect(t, has && err == .None) {return}
	sc.admitted_source, sc.has_admitted_source, sc.admitted_revision = built, true, 1
	built_catalog := raw_data(built.catalog)
	testing.expect_value(t, apply_content(a, &s, sc.allocator), ds.Error.None)
	testing.expect(t, !sc.has_admitted_source && sc.admitted_revision == 0)
	// Same storage: the scene adopted the admitted source, it did not rebuild.
	testing.expect(t, raw_data(a.sc.src.catalog) == built_catalog)
	testing.expect_value(t, a.sc.src.grouping, ds.Grouping.Models)

	// Actual grouping switch: the stale source is destroyed and the scene rebuilt.
	built, has, err = admit_source(&s, .Models, context.allocator)
	if !testing.expect(t, has && err == .None) {return}
	sc.admitted_source, sc.has_admitted_source, sc.admitted_revision = built, true, 1
	a.grouping = .Machines
	testing.expect_value(t, apply_content(a, &s, sc.allocator), ds.Error.None)
	testing.expect(t, !sc.has_admitted_source)
	testing.expect_value(t, a.sc.src.grouping, ds.Grouping.Machines)

	// Stale revision is dropped; a nil scope is tolerated.
	built, has, err = admit_source(&s, .Machines, context.allocator)
	if !testing.expect(t, has && err == .None) {return}
	sc.admitted_source, sc.has_admitted_source, sc.admitted_revision = built, true, 7
	testing.expect_value(t, apply_content(a, &s, sc.allocator), ds.Error.None)
	testing.expect(t, !sc.has_admitted_source)
	scope := a.scope
	a.scope = nil
	testing.expect_value(t, apply_content(a, &s, sc.allocator), ds.Error.None)
	a.scope = scope
}

@(test)
pump_timeout_is_bounded_and_idle_only :: proc(t: ^testing.T) {
	testing.expect_value(t, pump_timeout(.Live, 500), u32(500))
	testing.expect_value(t, pump_timeout(.Live, 5000), u32(MAX_IDLE_PUMP_TIMEOUT_MS))
	testing.expect_value(t, pump_timeout(.Closing, 5000), u32(PUMP_TIMEOUT_MS))
	testing.expect_value(t, pump_timeout(.Draining, 5000), u32(PUMP_TIMEOUT_MS))
	testing.expect_value(t, pump_timeout(.Idle, 0), u32(PUMP_TIMEOUT_MS))
	testing.expect_value(t, pump_timeout(.Idle, 8), u32(PUMP_TIMEOUT_MS))
	testing.expect_value(t, pump_timeout(.Idle, 500), u32(500))
	testing.expect_value(t, pump_timeout(.Idle, 5000), u32(MAX_IDLE_PUMP_TIMEOUT_MS))
}

@(test)
fractional_metrics_floor_to_whole_points :: proc(t: ^testing.T) {
	m := win.Metrics{width = 960, height = 539.5, scale = 2, pixel_w = 1920, pixel_h = 1079}
	r := floor_metrics(m)
	testing.expect_value(t, r.width, 960.0)
	testing.expect_value(t, r.height, 539.0)
	testing.expect_value(t, r.pixel_w, 1920)
	testing.expect_value(t, r.pixel_h, 1078)
	whole := win.Metrics{width = 960, height = 540, scale = 2, pixel_w = 1920, pixel_h = 1080}
	testing.expect_value(t, floor_metrics(whole), whole)
}

@(test)
kiro_overage_clamps_to_zero_remaining :: proc(t: ^testing.T) {
	f := fixture_make(1)
	defer fixture_destroy(&f)
	s := snapshot_for(f, 1, 10)
	providers := []tm.Provider{{key = .Kiro, status = .Ok, credits = {present = true, enabled = true, used = {present = true, value = 120}}}}
	s.tray.providers = providers
	s.tray.response_present = true
	p := ready_projection(&s, .Agents)
	testing.expect_value(t, p.subscriptions.count, 1)
	testing.expect_value(t, p.subscriptions.items[0].weekly_or_credit, i16(0))
}

@(test)
usage_enabled_rejects_id_zero :: proc(t: ^testing.T) {
	p: Settings_Panel
	testing.expect(t, !usage_enabled(&p, 0))
}

@(test)
fractional_resize_floors_the_scene_without_faulting :: proc(t: ^testing.T) {
	sc: Scope
	w: win.Window
	a := Attempt{scope = &sc, serial = 1, panel_present = true, win = &w}
	a.host.user = &a
	sc.attempt = &a
	sc.s.phase = .Live
	sc.s.outstanding = 1
	if !testing.expect_value(t, ds.init_resident(&a.sc, 960, 720, 2), ds.Error.None) {return}
	defer ds.destroy(&a.sc)
	a.scene_ready = true
	h := attempt_hooks()
	h.resize(&w, &a.host, win.Metrics{width = 960, height = 539.5, scale = 2, pixel_w = 1920, pixel_h = 1079})
	testing.expect(t, !a.mb.fault)
	vp := ds.observe(&a.sc).state.vp
	testing.expect_value(t, vp.w, i64(960))
	testing.expect_value(t, vp.h, i64(539))
	testing.expect_value(t, vp.scale, i64(2))
	// The settings page keeps the real drawable metrics.
	testing.expect_value(t, a.settings_h, 539.5)
}

@(private = "file")
dirty_snapshot :: proc(f: ^Fixture) -> Snapshot {
	s := snapshot_for(f^, 1, 10)
	rows := make([]uw.SessionRecord, len(f.sessions), context.temp_allocator)
	copy(rows, f.sessions)
	rows[0].model = "m\nx"
	rows[0].machine = "h\x7fz"
	s.source.sessions = rows
	return s
}

@(test)
admit_source_dirty_keys_report_allocation_never_invalid :: proc(t: ^testing.T) {
	f := fixture_make(1)
	defer fixture_destroy(&f)
	s := dirty_snapshot(&f)
	for n in 1 ..= 400 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		ref := Refusing{inner = mem.tracking_allocator(&track), fail_at = n}
		built, has, err := admit_source(&s, .Models, mem.Allocator{procedure = refusing_proc, data = &ref})
		if has {
			ds.source_destroy(&built)
		}
		if ref.refused == 0 {
			testing.expect_value(t, err, Error.None)
		} else {
			testing.expectf(t, err == .None || err == .Allocation, "allocation %d: unexpected %v", n, err)
		}
		testing.expectf(t, len(track.allocation_map) == 0, "allocation %d: %d leaked blocks", n, len(track.allocation_map))
		mem.tracking_allocator_destroy(&track)
		if ref.refused == 0 {break}
	}
}

@(test)
admission_targets_the_live_grouping :: proc(t: ^testing.T) {
	f := fixture_make(1)
	defer fixture_destroy(&f)
	s := snapshot_for(f, 1, 10)
	sc := Scope{allocator = context.allocator, accepted = loading_snapshot()}
	testing.expect_value(t, admission_grouping(&sc, &s), ds.Grouping.Agents)
	s.source.grouping = .Machines
	testing.expect_value(t, admission_grouping(&sc, &s), ds.Grouping.Machines)
	a := content_attempt(t, &sc)
	if a == nil {return}
	defer release_attempt(&sc)
	s.source.grouping = .Agents
	for g in ([2]ds.Grouping{.Models, .Machines}) {
		a.grouping = g
		testing.expect_value(t, admission_grouping(&sc, &s), g)
	}
	// Not Live: the snapshot's opening default again.
	sc.s.phase = .Closing
	testing.expect_value(t, admission_grouping(&sc, &s), ds.Grouping.Agents)
}

@(test)
rejected_offer_preserves_the_retained_source :: proc(t: ^testing.T) {
	f := fixture_make(1)
	defer fixture_destroy(&f)
	s := snapshot_for(f, 1, 10)
	sc := Scope{allocator = context.allocator, accepted = s}
	defer drop_admitted_source(&sc)
	built, has, err := admit_source(&s, .Models, context.allocator)
	if !testing.expect(t, has && err == .None) {return}
	sc.admitted_source, sc.has_admitted_source, sc.admitted_revision = built, true, 1
	sc.s.phase = .Live
	catalog := raw_data(sc.admitted_source.catalog)
	bad := s
	bad.revision = 0
	offer(&sc, &bad)
	testing.expect(t, sc.has_admitted_source && sc.admitted_revision == 1)
	testing.expect(t, raw_data(sc.admitted_source.catalog) == catalog)
	// A snapshot that fails semantic validation is refused the same way.
	invalid := s
	invalid.revision = 2
	rows := make([]uw.SessionRecord, 1, context.temp_allocator)
	rows[0] = f.sessions[0]
	rows[0].agent = "a\nb"
	invalid.source.sessions = rows
	offer(&sc, &invalid)
	testing.expect(t, sc.has_admitted_source && sc.admitted_revision == 1)
	testing.expect(t, raw_data(sc.admitted_source.catalog) == catalog)
}

@(test)
reopen_falls_back_and_live_switching_survives_dirty_keys :: proc(t: ^testing.T) {
	f := fixture_make(1)
	defer fixture_destroy(&f)
	s := dirty_snapshot(&f)
	sc := Scope{allocator = context.allocator, accepted = loading_snapshot()}
	a := content_attempt(t, &sc)
	if a == nil {return}
	sc.accepted, sc.have_accepted = s, true
	built, has, err := admit_source(&s, .Agents, context.allocator)
	if !testing.expect(t, has && err == .None) {return}
	sc.admitted_source, sc.has_admitted_source, sc.admitted_revision = built, true, 1
	testing.expect_value(t, apply_content(a, &s, sc.allocator), ds.Error.None)
	testing.expect(t, !sc.has_admitted_source)
	// Close and reopen: nothing retained, the new attempt rebuilds from the snapshot.
	release_attempt(&sc)
	r := prepare_attempt(&sc, 2)
	if !testing.expect(t, r.ok) {return}
	a = sc.attempt
	defer release_attempt(&sc)
	sc.s.serial, sc.s.outstanding, sc.s.phase = 2, 2, .Live
	// Live switching Agents -> Models -> Machines with control characters in keys.
	for want in ([2]ds.Grouping{.Models, .Machines}) {
		a.mb.toolbar = .Group
		a.tool_generation = ds.observe(&a.sc).state.generation
		drain_group(a)
		testing.expect(t, !a.mb.fault)
		testing.expect_value(t, a.grouping, want)
		testing.expect_value(t, a.sc.src.grouping, want)
	}
	testing.expect_value(t, s.source.sessions[0].model, "m\nx")
}
