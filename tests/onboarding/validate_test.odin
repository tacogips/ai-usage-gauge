package onboarding_test

import "core:fmt"
import "core:os"
import "core:testing"
import p "core:sys/posix"
import gauge "../../odin/gauge_app"
import onb "../../odin/gauge_app/onboarding"

// ---- record codec ------------------------------------------------------------------------

SAMPLE_ENTRIES := [3]onb.Entry{
	{provider = .Claude, path = "/synthetic/a.jsonl"},
	{provider = .Codex, path = "/synthetic/b.jsonl"},
	{provider = .Antigravity, path = "/synthetic/brain/01234567-89ab-cdef-0123-456789abcdef/.system_generated/logs/transcript.jsonl"},
}

sample_entries :: proc() -> []onb.Entry {
	return SAMPLE_ENTRIES[:]
}

@(test)
record_round_trips_and_stores_nothing_else :: proc(t: ^testing.T) {
	sel := onb.Selection{revision = 41, entries = sample_entries(), limits = "/synthetic/limits.json"}
	data, ok := onb.encode(sel, context.temp_allocator)
	testing.expect(t, ok)
	testing.expect(t, onb.has_header(data))
	testing.expect_value(t, onb.header_revision(data), u32(41))
	back, st := onb.decode(data, context.allocator)
	defer onb.selection_destroy(&back, context.allocator)
	testing.expect_value(t, st, onb.Decode_Status.Ok)
	testing.expect_value(t, back.revision, u32(41))
	testing.expect_value(t, len(back.entries), 3)
	testing.expect_value(t, back.entries[2].provider, onb.Provider.Antigravity)
	testing.expect_value(t, back.entries[1].path, "/synthetic/b.jsonl")
	testing.expect_value(t, back.limits, "/synthetic/limits.json")

	none := onb.Selection{revision = 0, entries = sample_entries()}
	data2, ok2 := onb.encode(none, context.temp_allocator)
	testing.expect(t, ok2)
	back2, st2 := onb.decode(data2, context.allocator)
	defer onb.selection_destroy(&back2, context.allocator)
	testing.expect_value(t, st2, onb.Decode_Status.Ok)
	testing.expect_value(t, back2.limits, "")
}

@(test)
every_truncation_and_trailing_byte_is_rejected_as_damaged :: proc(t: ^testing.T) {
	sel := onb.Selection{revision = 3, entries = sample_entries(), limits = "/synthetic/limits.json"}
	data, _ := onb.encode(sel, context.temp_allocator)
	for n in 0 ..< len(data) {
		got, st := onb.decode(data[:n], context.allocator)
		if st == .Ok { onb.selection_destroy(&got, context.allocator) }
		testing.expectf(t, st != .Ok, "prefix of %d bytes decoded", n)
		if n >= onb.HEADER_BYTES { testing.expectf(t, st == .Damaged, "prefix %d status %v", n, st) }
	}
	extended := make([]u8, len(data) + 1, context.temp_allocator)
	copy(extended, data)
	got, st := onb.decode(extended, context.allocator)
	testing.expect_value(t, st, onb.Decode_Status.Damaged)
	_ = got
}

@(test)
malformed_records_are_classified_and_never_partially_returned :: proc(t: ^testing.T) {
	base := onb.Selection{revision = 3, entries = sample_entries(), limits = "/synthetic/limits.json"}
	data, _ := onb.encode(base, context.temp_allocator)

	mutate :: proc(data: []u8, at: int, value: u8) -> []u8 {
		c := make([]u8, len(data), context.temp_allocator)
		copy(c, data)
		c[at] = value
		return c
	}
	expect_status :: proc(t: ^testing.T, d: []u8, want: onb.Decode_Status, what: string) {
		sel, st := onb.decode(d, context.allocator)
		if st == .Ok { onb.selection_destroy(&sel, context.allocator) }
		testing.expectf(t, st == want, "%s: got %v want %v", what, st, want)
		if st != .Ok { testing.expectf(t, sel.entries == nil && sel.limits == "", "%s: partial result", what) }
	}

	expect_status(t, mutate(data, 0, 'X'), .Unrecognized, "marker")
	expect_status(t, mutate(data, 8, 2), .Unrecognized, "future version")
	expect_status(t, mutate(data, 8, 0), .Unrecognized, "version zero")
	// Layout: marker 0..7, version 8, revision 9..12, count 13..14, then the
	// first entry: tag 15, length 16..17, path from 18.
	expect_status(t, mutate(data, 14, 0), .Damaged, "zero count")
	expect_status(t, mutate(data, 14, 200), .Damaged, "count beyond bound")
	expect_status(t, mutate(data, 14, 100), .Damaged, "count beyond payload")
	expect_status(t, mutate(data, 13, 1), .Damaged, "count high byte")
	expect_status(t, mutate(data, 15, 0), .Damaged, "tag zero")
	expect_status(t, mutate(data, 15, 4), .Damaged, "tag four")
	expect_status(t, mutate(data, 15, 255), .Damaged, "tag overflow")
	expect_status(t, mutate(data, len(data) - len("/synthetic/limits.json") - 3, 2), .Damaged, "limits flag")
	expect_status(t, nil, .Unrecognized, "empty")
	expect_status(t, data[:onb.HEADER_BYTES - 1], .Unrecognized, "short header")

	// Length prefixes pointing past the end or at zero.
	expect_status(t, mutate(data, 16, 0xff), .Damaged, "path length overflow")
	expect_status(t, mutate(data, 17, 0), .Damaged, "path length zero")

	// Paths must already be canonical and typed as data.
	bad_paths := []string{
		"relative/path.jsonl",
		"/a/../b.jsonl",
		"/a/./b.jsonl",
		"//a/b.jsonl",
		"/a/b/",
		"/a/b\nc.jsonl",
		"/a/b\x00c.jsonl",
		"/a/\xffb.jsonl",
		"",
	}
	for bp in bad_paths {
		// Craft the record by hand: encode refuses most of these.
		raw := make([dynamic]u8, 0, 64, context.temp_allocator)
		append(&raw, ..bytes(onb.MARKER))
		append(&raw, 1, 0, 0, 0, 1, 0, 1, 1, u8(len(bp) >> 8), u8(len(bp)))
		append(&raw, ..bytes(bp))
		append(&raw, 0)
		expect_status(t, raw[:], .Damaged, bp)
	}

	// Repeated paths and a limits file equal to a log.
	dup := onb.Selection{entries = []onb.Entry{{provider = .Claude, path = "/s/a"}, {provider = .Codex, path = "/s/a"}}}
	dd, dok := onb.encode(dup, context.temp_allocator)
	testing.expect(t, dok)
	expect_status(t, dd, .Damaged, "repeated path")
	same := onb.Selection{entries = []onb.Entry{{provider = .Claude, path = "/s/a"}}, limits = "/s/a"}
	sd, sok := onb.encode(same, context.temp_allocator)
	testing.expect(t, sok)
	expect_status(t, sd, .Damaged, "limits repeats log")
}

@(test)
record_bounds_hold_at_and_beyond_their_limits :: proc(t: ^testing.T) {
	// 128 logs encode and decode; 129 do not encode.
	entries := make([]onb.Entry, 129, context.temp_allocator)
	for i in 0 ..< 129 {
		entries[i] = onb.Entry{provider = .Claude, path = fmt.tprintf("/synthetic/log-%03d.jsonl", i)}
	}
	ok128, enc128 := onb.encode(onb.Selection{entries = entries[:128]}, context.temp_allocator)
	testing.expect(t, enc128)
	back, st := onb.decode(ok128, context.allocator)
	testing.expect_value(t, st, onb.Decode_Status.Ok)
	testing.expect_value(t, len(back.entries), 128)
	onb.selection_destroy(&back, context.allocator)
	_, enc129 := onb.encode(onb.Selection{entries = entries[:129]}, context.temp_allocator)
	testing.expect(t, !enc129)
	testing.expect(t, onb.MAX_RECORD_BYTES == 1 << 20)

	// 2048-byte paths pass the canonical check, 2049 do not.
	fill := make([]u8, 2049, context.temp_allocator)
	for i in 0 ..< len(fill) { fill[i] = 'a' }
	fill[0] = '/'
	testing.expect_value(t, onb.path_canonical(string(fill[:2048]), context.allocator), onb.Path_Status.Ok)
	testing.expect_value(t, onb.path_canonical(string(fill[:2049]), context.allocator), onb.Path_Status.Syntax)
	_, e2048 := onb.encode(onb.Selection{entries = []onb.Entry{{provider = .Claude, path = string(fill[:2048])}}}, context.temp_allocator)
	_, e2049 := onb.encode(onb.Selection{entries = []onb.Entry{{provider = .Claude, path = string(fill[:2049])}}}, context.temp_allocator)
	testing.expect(t, e2048)
	testing.expect(t, !e2049)
}

// ---- Antigravity conversation identity -------------------------------------------------------

@(test)
antigravity_paths_must_name_a_verifiable_conversation :: proc(t: ^testing.T) {
	good := []string{
		"/h/brain/01234567-89ab-cdef-0123-456789abcdef/.system_generated/logs/transcript.jsonl",
		"/brain/01234567-89ab-cdef-0123-456789abcdef/.system_generated/logs/transcript_full.jsonl",
	}
	for g in good {
		id, ok := onb.conversation_of(g, context.allocator)
		testing.expect(t, ok)
		testing.expect_value(t, id, "01234567-89ab-cdef-0123-456789abcdef")
		delete(id, context.allocator)
	}
	upper, ok := onb.conversation_of("/h/brain/0123ABCD-89AB-CDEF-0123-456789ABCDEF/.system_generated/logs/transcript.jsonl", context.allocator)
	testing.expect(t, ok)
	testing.expect_value(t, upper, "0123abcd-89ab-cdef-0123-456789abcdef")
	delete(upper, context.allocator)

	bad := []string{
		"/h/brain/01234567-89ab-cdef-0123-456789abcdef/.system_generated/logs/other.jsonl",
		"/h/brain/01234567-89ab-cdef-0123-456789abcdef/.system_generated/transcript.jsonl",
		"/h/brain/01234567-89ab-cdef-0123-456789abcdef/logs/transcript.jsonl",
		"/h/brain/01234567-89ab-cdef-0123-456789abcde/.system_generated/logs/transcript.jsonl",
		"/h/brain/01234567-89ab-cdef-0123-456789abcdeff/.system_generated/logs/transcript.jsonl",
		"/h/brain/0123456789abcdef0123456789abcdef0123/.system_generated/logs/transcript.jsonl",
		"/h/brain/01234567-89ab-cdef-0123-456789abcdeg/.system_generated/logs/transcript.jsonl",
		"/h/brain/01234567_89ab-cdef-0123-456789abcdef/.system_generated/logs/transcript.jsonl",
		"/h/brains/01234567-89ab-cdef-0123-456789abcdef/.system_generated/logs/transcript.jsonl",
		"/h/brain/01234567-89ab-cdef-0123-456789abcdef/.system_generated/logs/transcript.jsonl.bak",
		"/h/x/01234567-89ab-cdef-0123-456789abcdef/.system_generated/logs/transcript.jsonl",
		"/brain/.system_generated/logs/transcript.jsonl",
		"transcript.jsonl",
	}
	for b in bad {
		_, bok := onb.conversation_of(b, context.allocator)
		testing.expectf(t, !bok, "accepted %q", b)
	}
}

// ---- filesystem validation ---------------------------------------------------------------

with_session :: proc(t: ^testing.T, f: Fixture) -> ^onb.Session {
	s, st := onb.open_session(f.state_dir, env_of(f), context.allocator)
	testing.expect_value(t, st, onb.Open_Status.Ok)
	return s
}

check :: proc(s: ^onb.Session, entries: []onb.Entry, limits := "") -> onb.File_Error {
	anchor := s.anchor
	return onb.validate_selection(onb.Selection{entries = entries, limits = limits}, &anchor, context.allocator)
}

@(test)
symlinks_special_files_and_missing_sources_are_rejected :: proc(t: ^testing.T) {
	f := fixture(t)
	s := with_session(t, f)
	defer onb.session_close(s)
	real := make_log(t, f, "real.jsonl")
	testing.expect_value(t, check(s, []onb.Entry{{provider = .Claude, path = real}}), onb.File_Error.None)

	leaf := fmt_path(f, "logs/leaf-link.jsonl")
	testing.expect(t, os.symlink(real, leaf) == nil)
	testing.expect_value(t, check(s, []onb.Entry{{provider = .Claude, path = leaf}}), onb.File_Error.Unsafe)

	dir_link := fmt_path(f, "dir-link")
	testing.expect(t, os.symlink(fmt_path(f, "logs"), dir_link) == nil)
	through := fmt.tprintf("%s/real.jsonl", dir_link)
	testing.expect_value(t, check(s, []onb.Entry{{provider = .Claude, path = through}}), onb.File_Error.Unsafe)

	fifo := fmt_path(f, "logs/pipe.jsonl")
	testing.expect(t, p.mkfifo(cstr(fifo), p.mode_t{.IRUSR, .IWUSR}) == .OK)
	testing.expect_value(t, check(s, []onb.Entry{{provider = .Claude, path = fifo}}), onb.File_Error.Unsafe)
	testing.expect_value(t, check(s, []onb.Entry{{provider = .Claude, path = fmt_path(f, "logs")}}), onb.File_Error.Unsafe)
	testing.expect_value(t, check(s, []onb.Entry{{provider = .Claude, path = fmt_path(f, "logs/absent.jsonl")}}), onb.File_Error.Missing)
	testing.expect_value(t, check(s, []onb.Entry{{provider = .Claude, path = fmt_path(f, "nodir/absent.jsonl")}}), onb.File_Error.Missing)

	// Syntax: relative, traversal, doubled separators, controls.
	for bad in ([]string{"logs/real.jsonl", "/a/../real.jsonl", "//logs/real.jsonl", "/logs/re\nal"}) {
		testing.expect_value(t, check(s, []onb.Entry{{provider = .Claude, path = bad}}), onb.File_Error.Syntax)
	}

	// Limits are validated like any other file.
	testing.expect_value(t, check(s, []onb.Entry{{provider = .Claude, path = real}}, leaf), onb.File_Error.Unsafe)
	testing.expect_value(t, check(s, []onb.Entry{{provider = .Claude, path = real}}, real), onb.File_Error.Duplicate)
	other := make_log(t, f, "limits.json")
	testing.expect_value(t, check(s, []onb.Entry{{provider = .Claude, path = real}}, other), onb.File_Error.None)
}

@(test)
duplicates_by_path_identity_and_conversation_are_rejected :: proc(t: ^testing.T) {
	f := fixture(t)
	s := with_session(t, f)
	defer onb.session_close(s)
	a := make_log(t, f, "a.jsonl")
	b := fmt_path(f, "logs/hard.jsonl")
	testing.expect(t, p.link(cstr(a), cstr(b)) == .OK)
	testing.expect_value(t, check(s, []onb.Entry{{provider = .Claude, path = a}, {provider = .Claude, path = a}}), onb.File_Error.Duplicate)
	testing.expect_value(t, check(s, []onb.Entry{{provider = .Claude, path = a}, {provider = .Codex, path = b}}), onb.File_Error.Duplicate)
	testing.expect_value(t, check(s, []onb.Entry{{provider = .Claude, path = a}}, b), onb.File_Error.Duplicate)

	uuid := "01234567-89ab-cdef-0123-456789abcdef"
	t1 := make_agy(t, f, uuid, "transcript.jsonl")
	t2 := make_agy(t, f, uuid, "transcript_full.jsonl")
	testing.expect_value(t, check(s, []onb.Entry{{provider = .Antigravity, path = t1}}), onb.File_Error.None)
	testing.expect_value(t, check(s, []onb.Entry{{provider = .Antigravity, path = t1}, {provider = .Antigravity, path = t2}}), onb.File_Error.Duplicate)
	testing.expect_value(t, check(s, []onb.Entry{{provider = .Antigravity, path = a}}), onb.File_Error.Conversation)
	// An Antigravity-shaped path is not accepted as a Claude log by shape alone,
	// but it is a valid regular file for a provider that needs no conversation.
	testing.expect_value(t, check(s, []onb.Entry{{provider = .Claude, path = t1}}), onb.File_Error.None)
}

@(test)
state_storage_and_lock_aliases_are_excluded :: proc(t: ^testing.T) {
	f := fixture(t)
	s := with_session(t, f)
	defer onb.session_close(s)
	lock := in_state(f, "gauge.lock")
	testing.expect_value(t, check(s, []onb.Entry{{provider = .Claude, path = lock}}), onb.File_Error.Excluded)
	testing.expect(t, write_file(in_state(f, "anything.json"), bytes("{}")))
	testing.expect_value(t, check(s, []onb.Entry{{provider = .Claude, path = in_state(f, "anything.json")}}), onb.File_Error.Excluded)
	real := make_log(t, f, "real.jsonl")
	testing.expect_value(t, check(s, []onb.Entry{{provider = .Claude, path = real}}, lock), onb.File_Error.Excluded)
	// Alternate spellings are not canonical and never reach the filesystem.
	testing.expect_value(t, check(s, []onb.Entry{{provider = .Claude, path = fmt.tprintf("%s/./gauge.lock", f.state_dir)}}), onb.File_Error.Syntax)
	testing.expect_value(t, check(s, []onb.Entry{{provider = .Claude, path = fmt.tprintf("%s/../Gauge/gauge.lock", f.state_dir)}}), onb.File_Error.Syntax)
	// A hard link to the lease file elsewhere is the same file.
	alias := fmt_path(f, "logs/lock-alias.jsonl")
	testing.expect(t, p.link(cstr(lock), cstr(alias)) == .OK)
	testing.expect_value(t, check(s, []onb.Entry{{provider = .Claude, path = alias}}), onb.File_Error.Excluded)
}

@(test)
one_hundred_twenty_eight_logs_pass_and_one_more_fails :: proc(t: ^testing.T) {
	f := fixture(t)
	s := with_session(t, f)
	defer onb.session_close(s)
	entries := make([]onb.Entry, 129, context.temp_allocator)
	for i in 0 ..< 129 {
		entries[i] = onb.Entry{provider = .Codex, path = make_log(t, f, fmt.tprintf("n%03d.jsonl", i))}
	}
	testing.expect_value(t, check(s, entries[:128]), onb.File_Error.None)
	testing.expect_value(t, check(s, entries[:129]), onb.File_Error.Count)
	testing.expect_value(t, check(s, nil), onb.File_Error.Count)

	// The real parser agrees with the staged arguments at the bound.
	cfg, berr, perr := onb.build_config(onb.Selection{entries = entries[:128]}, f.state_dir, context.allocator)
	defer gauge.destroy_config(&cfg)
	testing.expect_value(t, berr, onb.Build_Error.None)
	testing.expect_value(t, perr, gauge.Config_Error.None)
	testing.expect_value(t, len(cfg.files), 128)
	testing.expect_value(t, cfg.rate_limits, "")
}

// ---- same-process lease guard --------------------------------------------------------------

@(test)
second_open_in_the_same_process_is_busy_without_a_second_descriptor :: proc(t: ^testing.T) {
	f := fixture(t)
	first, st := onb.open_session(f.state_dir, env_of(f), context.allocator)
	testing.expect_value(t, st, onb.Open_Status.Ok)
	second, st2 := onb.open_session(f.state_dir, env_of(f), context.allocator)
	testing.expect_value(t, st2, onb.Open_Status.Busy)
	testing.expect(t, second == nil)
	// The first lease survived the refused attempt.
	third, st3 := onb.open_session(f.state_dir, env_of(f), context.allocator)
	testing.expect_value(t, st3, onb.Open_Status.Busy)
	testing.expect(t, third == nil)
	onb.session_close(first)
	again, st4 := onb.open_session(f.state_dir, env_of(f), context.allocator)
	testing.expect_value(t, st4, onb.Open_Status.Ok)
	onb.session_close(again)
}

// ---- finite model, mirrored from the Lean theorems and the Quint model ---------------------------

@(test)
commit_verdict_matches_the_reference_for_all_small_inputs :: proc(t: ^testing.T) {
	for approved in ([]bool{false, true}) {
		for valid in ([]bool{false, true}) {
			for lease in ([]bool{false, true}) {
				for expected in 0 ..< u32(4) {
					for stored in 0 ..< u32(4) {
						for limit in 0 ..< u32(4) {
							got := onb.commit_verdict(onb.Commit_Facts{approved, valid, lease, expected, stored}, limit)
							want: onb.Commit_Verdict
							switch {
							case !(approved && valid && lease): want = .Denied
							case expected != stored: want = .Stale
							case stored >= limit: want = .Overflow
							case: want = .Allowed
							}
							testing.expect_value(t, got, want)
							// Allowed implies every requirement (the Lean theorem).
							if got == .Allowed {
								testing.expect(t, approved && valid && lease && expected == stored && stored < limit)
							}
						}
					}
				}
			}
		}
	}
}

Model_Move :: struct {
	act:  onb.Action,
	who:  int,
	arg:  u8,
}

model_safe :: proc(m: onb.Model, limit: u32) -> bool {
	if m.revision > limit || (m.revision == 0) != (m.published == 0) || m.published > 2 || m.holder > 2 { return false }
	for i in 0 ..< 2 {
		if m.approved[i] && m.draft[i] == 0 { return false }
		if m.draft[i] != 0 && m.base[i] > m.revision { return false }
	}
	return m.last != .Committed || m.revision >= 1
}

@(test)
model_invariants_hold_over_every_short_action_sequence :: proc(t: ^testing.T) {
	moves := make([dynamic]Model_Move, 0, 20, context.temp_allocator)
	for who in 1 ..= 2 {
		append(&moves, Model_Move{.Acquire, who, 0}, Model_Move{.Release, who, 0}, Model_Move{.Approve, who, 0})
		append(&moves, Model_Move{.Cancel, who, 0}, Model_Move{.Commit, who, 0}, Model_Move{.Fail, who, 0})
		append(&moves, Model_Move{.Edit, who, 1}, Model_Move{.Edit, who, 2})
	}
	append(&moves, Model_Move{.External, 0, 1}, Model_Move{.External, 0, 2})

	// Depth-first over all sequences of length 5 from init: 18^5 states.
	visited := 0
	explore :: proc(t: ^testing.T, m: onb.Model, depth: int, moves: []Model_Move, visited: ^int) {
		visited^ += 1
		if !model_safe(m, 2) {
			testing.expectf(t, false, "invariant broken at depth %d: %v", depth, m)
			return
		}
		if depth == 0 { return }
		for mv in moves {
			next := m
			onb.model_apply(&next, mv.act, mv.who, mv.arg, 2)
			// Staleness is never silently committed.
			if mv.act == .Commit && next.last == .Committed {
				i := mv.who - 1
				testing.expect(t, m.holder == u8(mv.who) && m.approved[i] && m.draft[i] != 0 && m.base[i] == m.revision && m.revision < 2)
			}
			// Failure and denial never change the published record.
			if next.last == .Failed || next.last == .Denied || next.last == .Stale || next.last == .Overflow {
				if mv.act != .External {
					testing.expect(t, next.published == m.published && next.revision == m.revision)
				}
			}
			explore(t, next, depth - 1, moves, visited)
		}
	}
	init: onb.Model
	onb.model_apply(&init, .Init, 0, 0, 2)
	explore(t, init, 5, moves[:], &visited)
	testing.expect(t, visited > 1_000_000)
}

@(test)
model_witnesses_match_the_quint_runs :: proc(t: ^testing.T) {
	m: onb.Model
	go :: proc(m: ^onb.Model, act: onb.Action, who: int, arg: u8) {
		onb.model_apply(m, act, who, arg, 2)
	}
	// stale: contender 1 keeps a base-0 draft while contender 2 commits.
	go(&m, .Init, 0, 0)
	go(&m, .Acquire, 1, 0)
	go(&m, .Edit, 1, 1)
	go(&m, .Release, 1, 0)
	go(&m, .Acquire, 2, 0)
	go(&m, .Edit, 2, 2)
	go(&m, .Approve, 2, 0)
	go(&m, .Commit, 2, 0)
	testing.expect(t, m.last == .Committed && m.published == 2 && m.revision == 1)
	go(&m, .Release, 2, 0)
	go(&m, .Acquire, 1, 0)
	go(&m, .Approve, 1, 0)
	go(&m, .Commit, 1, 0)
	testing.expect(t, m.last == .Stale && m.published == 2 && m.revision == 1 && m.draft[0] == 1)

	// duplicate launch is denied.
	go(&m, .Init, 0, 0)
	go(&m, .Acquire, 1, 0)
	go(&m, .Acquire, 2, 0)
	testing.expect(t, m.last == .Denied && m.holder == 1)
}
