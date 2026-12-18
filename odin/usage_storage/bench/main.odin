package main

// Fixed-corpus cold/warm benchmark harness for check.py (S7).
// Runs ONE fresh-process production worker refresh (scan -> indexed
// stage -> snapshot -> projection) against an explicit manifest and
// installs/discards the paired stage exactly like app_next fencing
// for a live job. Prints one BENCH line; parent measures wall time
// and child RSS.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import gauge "../../gauge_app"
import storage "../../usage_storage"
import S "../../usage_sources"

main :: proc() {
	a := context.allocator
	args := os.args
	if len(args) < 4 {
		fmt.eprintln("usage: bench <state_dir> <now_secs> <manifest>")
		os.exit(2)
	}
	state_dir := args[1]
	now_secs := i64(strconv.atoi(args[2]))
	manifest := args[3]
	data, rerr := os.read_entire_file(manifest, a)
	if rerr != nil { fmt.eprintln("manifest read failed"); os.exit(1) }
	defer delete(data, a)

	files := make([dynamic]gauge.File_Spec, 0, 12, a)
	defer {
		for f in files {
			if f.path != "" { delete(f.path, a) }
			if f.conversation != "" { delete(f.conversation, a) }
		}
		delete(files)
	}
	for line in strings.split(string(data), "\n", context.temp_allocator) {
		if line == "" { continue }
		parts := strings.split(line, "\t", context.temp_allocator)
		if len(parts) < 2 { continue }
		src := S.Source.Claude
		switch parts[0] {
		case "claude": src = .Claude
		case "codex": src = .Codex
		case "agy": src = .Antigravity
		}
		path, _ := strings.clone(parts[1], a)
		conv := ""
		if src == .Antigravity && len(parts) > 2 {
			conv, _ = strings.clone(parts[2], a)
		}
		append(&files, gauge.File_Spec{path = path, source = src, conversation = conv})
	}
	sdir, _ := strings.clone(state_dir, a)
	cfg := gauge.Config{
		state_dir = sdir,
		files = files[:],
		refresh_secs = 60,
		allocator = a,
	}
	defer delete(sdir, a)
	store, se := storage.open_locked(state_dir, a)
	if se != .None {
		fmt.eprintfln("open_locked: %v", se)
		os.exit(1)
	}
	defer storage.close(&store)
	w: gauge.Worker
	if !gauge.init_worker(&w, &cfg, a) { fmt.eprintln("worker init failed"); os.exit(1) }
	defer gauge.destroy_worker(&w)
	gauge.set_worker_store(&w, &store)
	w.fixed_now = true
	w.fixed_secs = now_secs
	job := gauge.Job{
		id = 1, epoch = 1,
		enabled_mask = gauge.configured_mask(&cfg),
		cycle = .Daily,
		binding_key = gauge.binding_key_for(&cfg, gauge.configured_mask(&cfg)),
	}
	t0 := time.now()
	scratch := mem.arena_allocator(&w.arena)
	res := gauge.refresh(&w, job, {}, scratch)
	elapsed := time.time_to_unix_nano(time.now()) - time.time_to_unix_nano(t0)
	mem.arena_free_all(&w.arena)
	if w.has_stage {
		_, ierr := storage.install(&store, &w.stage, job.id, job.epoch, false, false)
		if ierr != .None {
			// install discards on failure internally
			w.has_stage = false
		} else {
			w.has_stage = false
		}
	}
	input_total: u64
	token_total: u64
	for i in 0 ..< res.projection.cell_count {
		input_total += res.projection.cells[i].input
		token_total += res.projection.cells[i].total_tokens
	}
	st := w.last_index_stats
	fmt.printfln("BENCH outcome=%v input=%d tokens=%d decoders=%d hits=%d misses=%d staged=%d unchanged=%v overflow=%v elapsed_ns=%d",
		res.outcome, input_total, token_total, st.decoder_calls, st.hits, st.misses, st.staged_bytes, st.index_unchanged, st.index_overflow, elapsed)
	if res.outcome != .Ok { os.exit(1) }
}
