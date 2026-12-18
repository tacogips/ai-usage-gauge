package main

// SIGKILL crash-barrier harness for odin/usage_storage/check.py (S5).
// Drives the REAL storage save/install/clear paths; at the selected
// barrier point the process prints evidence and self-terminates
// with SIGKILL (no graceful teardown substitute). Normal binaries
// never set the barrier.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import ST ".."

Barrier_Ctx :: struct {
	point: int,
}

barrier_proc :: proc(ctx: rawptr, point: u8) {
	c := cast(^Barrier_Ctx)ctx
	if int(point) == c.point {
		fmt.eprintfln("BARRIER point=%d", point)
		_ = posix.kill(posix.getpid(), .SIGKILL)
		os.exit(70)
	}
}

die :: proc(code: int) {
	os.exit(code)
}

sample_prefs :: proc(a: mem.Allocator, budget: u64) -> ST.Preferences {
	p: ST.Preferences
	p.files = make([]ST.File_Tuple, 1, a)
	path, _ := strings.clone("/tmp/gauge-harness-src.jsonl", a)
	p.files[0] = ST.File_Tuple{source_tag = ST.SRC_TAG_CLAUDE, path = path}
	p.enabled_mask = ST.SRC_BIT_CLAUDE
	p.has_budget = budget > 0
	p.budget_cents = budget
	p.cycle_tag = ST.CYCLE_TAG_DAILY
	p.refresh_secs = 60
	p.pie_mask = 1
	p.ratio_mask = 1
	p.show_cost = true
	return p
}

open_or_die :: proc(dir: string, a: mem.Allocator, bctx: ^Barrier_Ctx) -> ST.Store {
	store, e := ST.open_locked(dir, a)
	if e != .None {
		fmt.eprintfln("open_locked failed: %v", e)
		die(1)
	}
	if bctx != nil {
		store.test_barrier = barrier_proc
		store.test_ctx = bctx
	}
	return store
}

install_text :: proc(store: ^ST.Store, text: string) -> ST.Error {
	base := ST.index_revision(store)
	stage, be := ST.begin_index(store, ST.Index_Binding{ticket = 41, epoch = 3, base_present = base.present, base_serial = base.serial})
	if be != .None { return be }
	if e := ST.stage_write(&stage, transmute([]u8)text); e != .None { ST.discard(&stage); return e }
	if e := ST.finish_stage(&stage); e != .None { ST.discard(&stage); return e }
	_, e := ST.install(store, &stage, 41, 3, false, false)
	return e
}

main :: proc() {
	a := context.allocator
	args := os.args
	if len(args) < 3 {
		fmt.eprintln("usage: crash_harness <mode> <state_dir> [args...]")
		die(2)
	}
	mode := args[1]
	dir := args[2]
	switch mode {
	case "prepare":
		store := open_or_die(dir, a, nil)
		defer ST.close(&store)
		p := sample_prefs(a, 100)
		defer ST.destroy_preferences(&p, a)
		rev, _, se := ST.save_preferences(&store, ST.Revision{}, &p)
		if se != .None { fmt.eprintfln("prepare save: %v", se); die(1) }
		fmt.printfln("PREPARED prefs_serial=%d", rev.serial)
		if e := install_text(&store, "GEN1"); e != .None { fmt.eprintfln("prepare install: %v", e); die(1) }
		fmt.println("PREPARED index=GEN1")
	case "save":
		// save <dir> <point> <budget_cents>
		point := int(strconv.atoi(args[3]))
		budget := u64(strconv.atoi(args[4]))
		bctx := Barrier_Ctx{point = point}
		store := open_or_die(dir, a, &bctx)
		defer ST.close(&store)
		loaded, rev, le := ST.load_preferences(&store, a)
		if le != .None { fmt.eprintfln("load: %v", le); die(1) }
		defer ST.destroy_preferences(&loaded, a)
		next := sample_prefs(a, budget)
		defer ST.destroy_preferences(&next, a)
		next.refresh_secs = loaded.refresh_secs
		new_rev, _, se := ST.save_preferences(&store, rev, &next)
		if se != .None { fmt.eprintfln("save: %v", se); die(1) }
		fmt.printfln("SAVED serial=%d", new_rev.serial)
	case "install":
		point := int(strconv.atoi(args[3]))
		text := args[4]
		bctx := Barrier_Ctx{point = point}
		store := open_or_die(dir, a, &bctx)
		defer ST.close(&store)
		if e := install_text(&store, text); e != .None { fmt.eprintfln("install: %v", e); die(1) }
		fmt.println("INSTALLED")
	case "clear":
		point := int(strconv.atoi(args[3]))
		bctx := Barrier_Ctx{point = point}
		store := open_or_die(dir, a, &bctx)
		defer ST.close(&store)
		_, ce := ST.clear_index(&store)
		if ce != .None { fmt.eprintfln("clear: %v", ce); die(1) }
		fmt.println("CLEARED")
	case "verify_prefs":
		expect_serial := u64(strconv.atoi(args[3]))
		expect_budget := u64(strconv.atoi(args[4]))
		store := open_or_die(dir, a, nil)
		defer ST.close(&store)
		loaded, rev, le := ST.load_preferences(&store, a)
		if le != .None { fmt.eprintfln("VERIFY-FAIL load=%v", le); die(1) }
		defer ST.destroy_preferences(&loaded, a)
		ok := rev.serial == expect_serial && loaded.budget_cents == expect_budget
		fmt.printfln("VERIFY prefs_serial=%d budget=%d expect_serial=%d expect_budget=%d ok=%v", rev.serial, loaded.budget_cents, expect_serial, expect_budget, ok)
		if !ok { die(1) }
	case "verify_index":
		expect_text := args[3]
		store := open_or_die(dir, a, nil)
		defer ST.close(&store)
		rdr, oe := ST.open_index(&store)
		if expect_text == "ABSENT" {
			ok := oe == .Missing
			fmt.printfln("VERIFY index=ABSENT err=%v ok=%v", oe, ok)
			if !ok { die(1) }
			return
		}
		if oe != .None { fmt.eprintfln("VERIFY-FAIL open_index=%v", oe); die(1) }
		defer ST.close_reader(&rdr)
		buf := make([]u8, int(rdr.payload_len), a)
		defer delete(buf, a)
		n, re := ST.reader_read_at(&rdr, 0, buf)
		ok := re == .None && n == len(expect_text) && string(buf) == expect_text
		fmt.printfln("VERIFY index=%s ok=%v", string(buf), ok)
		if !ok { die(1) }
	case:
		fmt.eprintln("unknown mode", mode)
		die(2)
	}
}
