#+test
#+build darwin
package resident_app

// Ready-content admission bounds and semantic validation, pure and headless. Fixtures
// come from the smoke fixture builders; every allocation is tracked.

import "base:runtime"
import "core:mem"
import "core:testing"
import tm "../tray_model"
import uw "../usage_windows"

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
