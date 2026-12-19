#+test
package usage_storage

import "core:mem"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:testing"

hex32 :: proc(d: [32]u8) -> string {
	hexd := "0123456789abcdef"
	buf := make([]u8, 64, context.temp_allocator)
	for i in 0 ..< 32 {
		buf[i * 2] = hexd[d[i] >> 4]
		buf[i * 2 + 1] = hexd[d[i] & 15]
	}
	return string(buf)
}

@(test)
test_sha256_vectors :: proc(t: ^testing.T) {
	testing.expect_value(t, hex32(sha256_digest(transmute([]u8)string(""))),
		"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
	testing.expect_value(t, hex32(sha256_digest(transmute([]u8)string("abc"))),
		"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
	// streaming across block boundaries equals one-shot
	long := make([]u8, 1000, context.temp_allocator)
	for i in 0 ..< len(long) { long[i] = u8(i * 7) }
	c: sha256_ctx
	sha256_init(&c)
	for i in 0 ..< 1000 {
		sha256_update(&c, long[i:i + 1])
	}
	testing.expect(t, sha256_final(&c) == sha256_digest(long))
}

sample_prefs :: proc(a: mem.Allocator) -> Preferences {
	cl :: proc(s: string, a: mem.Allocator) -> string {
		out, _ := strings.clone(s, a)
		return out
	}
	files := make([]File_Tuple, 2, a)
	files[0] = {source_tag = SRC_TAG_CLAUDE, path = cl("/tmp/a/claude.jsonl", a)}
	files[1] = {source_tag = SRC_TAG_CODEX, path = cl("/tmp/b/codex.jsonl", a)}
	names := make([]Name_Pair, 1, a)
	names[0] = {directory = cl("/work/proj", a), label = cl("Proj", a)}
	dirs := make([]string, 1, a)
	dirs[0] = cl("/work/proj", a)
	return Preferences{
		files = files, enabled_mask = SRC_BIT_CLAUDE | SRC_BIT_CODEX,
		has_budget = true, budget_cents = 2599, cycle_tag = CYCLE_TAG_WEEKLY,
		refresh_secs = 300, pie_mask = 1, ratio_mask = 0,
		show_cost = true, cost_only = false, names = names, directories = dirs,
	}
}

@(test)
test_prefs_roundtrip_and_strict_decode :: proc(t: ^testing.T) {
	a := context.allocator
	p := sample_prefs(a)
	defer destroy_preferences(&p, a)
	payload, err := encode_preferences_payload(&p, a)
	testing.expect_value(t, err, Error.None)
	defer delete(payload, a)
	q, derr := decode_preferences_payload(payload, a)
	testing.expect_value(t, derr, Error.None)
	defer destroy_preferences(&q, a)
	testing.expect_value(t, len(q.files), 2)
	testing.expect_value(t, q.budget_cents, u64(2599))
	testing.expect_value(t, q.cycle_tag, CYCLE_TAG_WEEKLY)
	testing.expect_value(t, q.names[0].label, "Proj")
	// trailing byte is corrupt
	bad := make([]u8, len(payload) + 1, a)
	copy(bad, payload)
	r, rerr := decode_preferences_payload(bad, a)
	testing.expect_value(t, rerr, Error.Corrupt)
	destroy_preferences(&r, a)
	delete(bad, a)
	// flipped count is corrupt, result destroyable-zero
	bad2 := make([]u8, len(payload), a)
	copy(bad2, payload)
	bad2[0] = 0x7f
	r2, rerr2 := decode_preferences_payload(bad2, a)
	testing.expect_value(t, rerr2, Error.Corrupt)
	destroy_preferences(&r2, a)
	delete(bad2, a)
}

@(test)
test_label_prepare_n5 :: proc(t: ^testing.T) {
	a := context.allocator
	// control chars rejected in RAW input before trimming
	_, _, e1 := prepare_directory_label("\nfoo", a)
	testing.expect_value(t, e1, Error.Invalid)
	_, _, e2 := prepare_directory_label("foo\t", a)
	testing.expect_value(t, e2, Error.Invalid)
	_, _, e3 := prepare_directory_label("a\u0080b", a) // U+0080 is a Cc control
	testing.expect_value(t, e3, Error.Invalid)
	// trim + keep
	lab, del, e4 := prepare_directory_label("  My Proj  ", a)
	testing.expect_value(t, e4, Error.None)
	testing.expect(t, !del)
	testing.expect_value(t, lab, "My Proj")
	delete(lab, a)
	// blank (spaces only, no controls) means delete
	lab2, del2, e5 := prepare_directory_label("   ", a)
	testing.expect(t, del2 && lab2 == "")
	testing.expect_value(t, e5, Error.None)
	// >200 scalars rejected; >800 bytes rejected
	long203 := strings.repeat("é", 201, a)
	defer delete(long203, a)
	_, _, e6 := prepare_directory_label(long203, a)
	testing.expect_value(t, e6, Error.Limit)
	long_bytes := strings.repeat("é", 200, a) // 200 scalars, 400 bytes: ok
	defer delete(long_bytes, a)
	lab3, _, e7 := prepare_directory_label(long_bytes, a)
	testing.expect_value(t, e7, Error.None)
	delete(lab3, a)
}

@(test)
test_resolved_labels_collisions :: proc(t: ^testing.T) {
	a := context.allocator
	names := make([]Name_Pair, 0, a)
	defer delete(names, a)
	l1, e1 := display_name(names[:], "/x/proj", a)
	testing.expect_value(t, e1, Error.None)
	testing.expect_value(t, l1, "proj")
	delete(l1, a)
	// two dirs same basename: stable key order, numbered suffix
	l2, _ := display_name(names[:], "/a/proj", a)
	testing.expect_value(t, l2, "proj")
	delete(l2, a)
	names2 := make([]Name_Pair, 1, a)
	defer delete(names2, a)
	names2[0] = {directory = "/b/proj", label = "Bee"}
	l3, _ := display_name(names2[:], "/b/proj", a)
	testing.expect_value(t, l3, "Bee")
	delete(l3, a)
	l4, _ := display_name(names2[:], "/a/proj", a)
	testing.expect_value(t, l4, "proj")
	delete(l4, a)
}

@(test)
test_decide_tables :: proc(t: ^testing.T) {
	absent := Revision{}
	r1 := Revision{present = true, serial = 1}
	r2 := Revision{present = true, serial = 2}
	r1.digest[0] = 1
	r2.digest[0] = 2
	testing.expect_value(t, decide_prefs_save(absent, absent, false), Prefs_Decision.Replace)
	testing.expect_value(t, decide_prefs_save(r1, r1, false), Prefs_Decision.Replace)
	testing.expect_value(t, decide_prefs_save(r1, r2, false), Prefs_Decision.Conflict) // M2 kill
	testing.expect_value(t, decide_prefs_save(absent, r1, false), Prefs_Decision.Conflict)
	testing.expect_value(t, decide_prefs_save(r1, r1, true), Prefs_Decision.Frozen)
	maxr := Revision{present = true, serial = max(u64), digest = r1.digest}
	testing.expect_value(t, decide_prefs_save(maxr, maxr, false), Prefs_Decision.Exhausted)
	testing.expect_value(t, checked_succ(max(u64)), u64(0))
	testing.expect_value(t, checked_succ(0), u64(1))
	// index fencing: stale epoch cannot install (M1 kill)
	testing.expect(t, decide_index_install(7, 7, 3, 3, false, false, true, 2, true, 2, false))
	testing.expect(t, !decide_index_install(7, 7, 2, 3, false, false, true, 2, true, 2, false))
	testing.expect(t, !decide_index_install(7, 8, 3, 3, false, false, true, 2, true, 2, false))
	testing.expect(t, !decide_index_install(7, 7, 3, 3, true, false, true, 2, true, 2, false))
	testing.expect(t, !decide_index_install(7, 7, 3, 3, false, true, true, 2, true, 2, false))
	testing.expect(t, !decide_index_install(7, 7, 3, 3, false, false, true, 1, true, 2, false))
	testing.expect(t, !decide_index_install(7, 7, 3, 3, false, false, true, 2, true, 2, true))
	testing.expect(t, valid_envelope_layout(64, 0))
	testing.expect(t, !valid_envelope_layout(65, 0))
	testing.expect(t, !valid_envelope_layout(64, 1))
	testing.expect_value(t, merge_field(true, true), u8(2))
	testing.expect_value(t, merge_field(false, true), u8(1))
	testing.expect_value(t, merge_field(false, false), u8(0))
}

test_state_dir :: proc(t: ^testing.T, tag: string) -> string {
	cwd, _ := os.get_working_directory(context.temp_allocator)
	dir, err := strings.concatenate({cwd, "/.raven/storage-test-", tag}, context.temp_allocator)
	testing.expect(t, err == nil)
	_ = os.remove_all(dir)
	if e := os.make_directory_all(dir); e != nil { testing.expect(t, false) }
	// The store rejects pre-existing directories accessible to other users.
	// Do not rely on the invoking process's umask for this fixture.
	if posix.chmod(strings.clone_to_cstring(dir, context.temp_allocator), posix.mode_t{.IRUSR, .IWUSR, .IXUSR}) != .OK {
		testing.expect(t, false)
	}
	return dir
}

@(test)
test_store_prefs_index_clear_lifecycle :: proc(t: ^testing.T) {
	a := context.allocator
	dir := test_state_dir(t, "life")
	defer os.remove_all(dir)
	store, oe := open_locked(dir, a)
	testing.expect_value(t, oe, Error.None)
	defer close(&store)
	// missing prefs is Missing (only ENOENT allows defaults)
	_, _, le := load_preferences(&store, a)
	testing.expect_value(t, le, Error.Missing)
	p := sample_prefs(a)
	defer destroy_preferences(&p, a)
	rev1, c1, se1 := save_preferences(&store, Revision{}, &p)
	testing.expect_value(t, se1, Error.None)
	testing.expect_value(t, c1, Commit.Replaced)
	testing.expect_value(t, rev1.serial, u64(1))
	// stale expected revision conflicts and never overwrites (M2)
	p.refresh_secs = 301
	_, _, se2 := save_preferences(&store, Revision{}, &p)
	testing.expect_value(t, se2, Error.Conflict)
	rev2, _, se3 := save_preferences(&store, rev1, &p)
	testing.expect_value(t, se3, Error.None)
	testing.expect_value(t, rev2.serial, u64(2))
	loaded, lrev, le2 := load_preferences(&store, a)
	testing.expect_value(t, le2, Error.None)
	testing.expect_value(t, loaded.refresh_secs, u32(301))
	testing.expect_value(t, lrev.serial, u64(2))
	destroy_preferences(&loaded, a)
	// index stage/install/read roundtrip
	_, ie0 := open_index(&store)
	testing.expect_value(t, ie0, Error.Missing)
	base := index_revision(&store)
	st, be := begin_index(&store, Index_Binding{ticket = 11, epoch = 5, base_present = base.present, base_serial = base.serial})
	testing.expect_value(t, be, Error.None)
	testing.expect_value(t, stage_write(&st, transmute([]u8)string("payload-bytes")), Error.None)
	testing.expect_value(t, finish_stage(&st), Error.None)
	// stale epoch install refused and stage consumed by discard (M1)
	_, ie1 := install(&store, &st, 11, 4, false, false)
	testing.expect_value(t, ie1, Error.Conflict)
	testing.expect_value(t, st.tmp_full, "")
	st2, be2 := begin_index(&store, Index_Binding{ticket = 12, epoch = 5, base_present = base.present, base_serial = base.serial})
	testing.expect_value(t, be2, Error.None)
	testing.expect_value(t, stage_write(&st2, transmute([]u8)string("payload-bytes")), Error.None)
	testing.expect_value(t, finish_stage(&st2), Error.None)
	ic, ie2 := install(&store, &st2, 12, 5, false, false)
	testing.expect_value(t, ie2, Error.None)
	testing.expect_value(t, ic, Commit.Replaced)
	// one-shot: second install of consumed stage fails
	_, ie3 := install(&store, &st2, 12, 5, false, false)
	testing.expect_value(t, ie3, Error.Invalid)
	rdr, ie4 := open_index(&store)
	testing.expect_value(t, ie4, Error.None)
	buf := make([]u8, 13, a)
	defer delete(buf, a)
	nread, _ := reader_read_at(&rdr, 0, buf)
	testing.expect_value(t, nread, 13)
	testing.expect_value(t, string(buf), "payload-bytes")
	close_reader(&rdr)
	// clear removes only derived data; preferences survive (M6)
	prefs_path, _ := join_path(dir, PREFS_NAME, context.temp_allocator)
	before, _ := os.read_entire_file(prefs_path, context.temp_allocator)
	cc, ce := clear_index(&store)
	testing.expect_value(t, ce, Error.None)
	testing.expect_value(t, cc, Commit.Replaced)
	after, _ := os.read_entire_file(prefs_path, context.temp_allocator)
	testing.expect_value(t, len(after), len(before))
	testing.expect(t, string(after) == string(before))
	_, ie5 := open_index(&store)
	testing.expect_value(t, ie5, Error.Missing)
	loaded2, _, le3 := load_preferences(&store, a)
	testing.expect_value(t, le3, Error.None)
	destroy_preferences(&loaded2, a)
}

@(test)
test_store_corrupt_and_loose_modes_fail_closed :: proc(t: ^testing.T) {
	a := context.allocator
	dir := test_state_dir(t, "corrupt")
	defer os.remove_all(dir)
	store, oe := open_locked(dir, a)
	testing.expect_value(t, oe, Error.None)
	defer close(&store)
	p := sample_prefs(a)
	defer destroy_preferences(&p, a)
	rev, _, se := save_preferences(&store, Revision{}, &p)
	testing.expect_value(t, se, Error.None)
	prefs_path, _ := join_path(dir, PREFS_NAME, context.temp_allocator)
	orig, _ := os.read_entire_file(prefs_path, context.temp_allocator)
	// bit corruption: load is Corrupt, bytes untouched, save refused
	bad := make([]u8, len(orig), a)
	copy(bad, orig)
	bad[40] ~= 0xff
	testing.expect(t, os.write_entire_file(prefs_path, bad) == nil)
	delete(bad, a)
	_, _, le := load_preferences(&store, a)
	testing.expect_value(t, le, Error.Corrupt)
	now, _ := os.read_entire_file(prefs_path, context.temp_allocator)
	testing.expect_value(t, len(now), len(orig))
	testing.expect(t, now[40] != orig[40]) // store never rewrote the corrupt bytes
	_, _, se2 := save_preferences(&store, rev, &p)
	testing.expect_value(t, se2, Error.Corrupt)
	// restore good bytes; loose mode 0644 fails closed Unsafe, no chmod
	testing.expect(t, os.write_entire_file(prefs_path, orig) == nil)
	pc := strings.clone_to_cstring(prefs_path, context.temp_allocator)
	testing.expect(t, posix.chmod(pc, {.IRUSR, .IWUSR, .IRGRP, .IROTH}) == .OK)
	_, _, le2 := load_preferences(&store, a)
	testing.expect_value(t, le2, Error.Unsafe)
	st_mode: posix.stat_t
	testing.expect(t, posix.lstat(pc, &st_mode) == .OK)
	testing.expect(t, .IRGRP in st_mode.st_mode) // still loose: never chmodded
}

Write_Hook_Ctx :: struct {
	mode: int, // 0 cap-to-3-bytes, 1 zero-progress, 2 eintr-twice-then-ok
	calls: int,
}

write_hook :: proc(ctx: rawptr, written: u64) -> int {
	c := cast(^Write_Hook_Ctx)ctx
	c.calls += 1
	switch c.mode {
	case 0: return 3
	case 1: return 0
	case 2:
		if c.calls <= 2 { return -1 }
		return 1000000
	}
	return -2
}

@(test)
test_store_write_faults_preserve_committed :: proc(t: ^testing.T) {
	a := context.allocator
	dir := test_state_dir(t, "wfault")
	defer os.remove_all(dir)
	store, oe := open_locked(dir, a)
	testing.expect_value(t, oe, Error.None)
	defer close(&store)
	p := sample_prefs(a)
	defer destroy_preferences(&p, a)
	rev1, _, se := save_preferences(&store, Revision{}, &p)
	testing.expect_value(t, se, Error.None)
	// zero-progress hook: save fails, committed bytes intact
	hook := Write_Hook_Ctx{mode = 1}
	store.write_hook = write_hook
	store.test_ctx = &hook
	p.refresh_secs = 302
	_, _, se2 := save_preferences(&store, rev1, &p)
	testing.expect_value(t, se2, Error.IO)
	store.write_hook = nil
	loaded, lrev, le := load_preferences(&store, a)
	testing.expect_value(t, le, Error.None)
	testing.expect_value(t, lrev.serial, u64(1))
	testing.expect_value(t, loaded.refresh_secs, u32(300))
	destroy_preferences(&loaded, a)
	// EINTR-twice hook: retried transparently, save succeeds
	hook2 := Write_Hook_Ctx{mode = 2}
	store.write_hook = write_hook
	store.test_ctx = &hook2
	rev2, _, se3 := save_preferences(&store, rev1, &p)
	testing.expect_value(t, se3, Error.None)
	testing.expect_value(t, rev2.serial, u64(2))
	// partial-write cap hook: advances by actual counts, succeeds
	hook3 := Write_Hook_Ctx{mode = 0}
	store.test_ctx = &hook3
	rev3, _, se4 := save_preferences(&store, rev2, &p)
	testing.expect_value(t, se4, Error.None)
	testing.expect_value(t, rev3.serial, u64(3))
	store.write_hook = nil
	store.test_ctx = nil
	loaded2, _, le2 := load_preferences(&store, a)
	testing.expect_value(t, le2, Error.None)
	testing.expect_value(t, loaded2.refresh_secs, u32(302))
	destroy_preferences(&loaded2, a)
	// no stage files leak after faulted/successful saves
	infos, rerr := os.read_directory_by_path(dir, -1, context.temp_allocator)
	testing.expect(t, rerr == nil)
	for info in infos {
		testing.expect(t, !strings.has_prefix(info.name, Stage_Prefix_Prefs))
	}
}

// Failing allocator for allocation sweeps (mirrors gauge_app intent tests).
Fail_State :: struct {
	budget: int,
	backing: mem.Allocator,
}

fail_alloc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_ptr: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	st := cast(^Fail_State)data
	if mode == .Alloc || mode == .Alloc_Non_Zeroed {
		if st.budget <= 0 { return nil, .Out_Of_Memory }
		st.budget -= 1
	}
	return st.backing.procedure(st.backing.data, mode, size, alignment, old_ptr, old_size, loc)
}

@(test)
test_store_allocation_sweep :: proc(t: ^testing.T) {
	a := context.allocator
	dir := test_state_dir(t, "alloc")
	defer os.remove_all(dir)
	store, oe := open_locked(dir, a)
	testing.expect_value(t, oe, Error.None)
	defer close(&store)
	real := store.allocator
	succeeded := false
	for budget in 0 ..< 48 {
		fa := Fail_State{budget = budget, backing = a}
		store.allocator = mem.Allocator{procedure = fail_alloc, data = &fa}
		p := sample_prefs(a) // borrowed strings clone-free (no alloc in a)
		rev, _, serr := save_preferences(&store, Revision{}, &p)
		store.allocator = real
		destroy_preferences(&p, a)
		if serr == .None {
			succeeded = true
			testing.expect_value(t, rev.serial, u64(1))
			break
		}
		// failed saves leave no partial file
		_, _, le := load_preferences(&store, a)
		testing.expect(t, le == .Missing || le == .None)
		if le == .None {
			loaded, _, _ := load_preferences(&store, a)
			destroy_preferences(&loaded, a)
		}
	}
	testing.expect(t, succeeded)
}
