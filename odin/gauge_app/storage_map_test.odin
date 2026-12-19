#+test
package gauge_app

import "core:mem"
import "core:strings"
import "core:testing"
import storage "../usage_storage"
import SW "../usage_snapshot/windows"

@(test)
test_parse_options_presence :: proc(t: ^testing.T) {
	a := context.allocator
	// No flags beyond state-dir: nothing present (defaults must not
	// overwrite stored values at merge time).
	o1, e1 := parse_options([]string{"--state-dir", "/tmp/state-x"}, a)
	testing.expect_value(t, e1, Config_Error.None)
	defer destroy_options(&o1)
	testing.expect(t, !o1.has_files && !o1.has_refresh && !o1.has_budget && !o1.has_cycle)
	testing.expect(t, !o1.has_names && !o1.has_directories && !o1.all_directories && !o1.clear_cache)

	o2, e2 := parse_options([]string{
		"--state-dir", "/tmp/state-x",
		"--claude", "/tmp/state-x/in.jsonl",
		"--refresh", "120", "--cycle", "weekly",
		"--budget", "12.50",
		"--name", "/work/proj", "  My Label  ",
		"--directory", "/work/proj",
	}, a)
	testing.expect_value(t, e2, Config_Error.None)
	defer destroy_options(&o2)
	testing.expect(t, o2.has_files && o2.has_refresh && o2.refresh_secs == 120)
	testing.expect(t, o2.has_cycle && o2.cycle == .Weekly)
	testing.expect(t, o2.has_budget && o2.budget_cents == 1250)
	testing.expect(t, o2.has_names && len(o2.names) == 1)
	testing.expect(t, o2.has_directories && len(o2.directories) == 1)

	// duplicates and mutual exclusion fail
	_, e3 := parse_options([]string{"--state-dir", "/tmp/state-x", "--state-dir", "/tmp/state-y"}, a)
	testing.expect_value(t, e3, Config_Error.Usage)
	_, e4 := parse_options([]string{"--state-dir", "/tmp/state-x", "--directory", "/a", "--all-directories"}, a)
	testing.expect_value(t, e4, Config_Error.Usage)
	_, e5 := parse_options([]string{"--state-dir", "/tmp/state-x", "--all-directories", "--directory", "/a"}, a)
	testing.expect_value(t, e5, Config_Error.Usage)
	_, e6 := parse_options([]string{"--state-dir", "/tmp/state-x", "--name", "/a", "x", "--name", "/a", "y"}, a)
	testing.expect_value(t, e6, Config_Error.Usage)
	_, e7 := parse_options([]string{"--state-dir", "/tmp/state-x", "--cycle", "monthly"}, a)
	testing.expect_value(t, e7, Config_Error.Usage)
	_, e8 := parse_options([]string{"--bogus"}, a)
	testing.expect_value(t, e8, Config_Error.Usage)

	// strict parse rejects storage-only flags and zero files
	_, e9 := parse([]string{"--state-dir", "/tmp/state-x", "--cycle", "weekly", "--claude", "/tmp/state-x/in.jsonl"}, a)
	testing.expect_value(t, e9, Config_Error.Usage)
	_, e10 := parse([]string{"--state-dir", "/tmp/state-x"}, a)
	testing.expect_value(t, e10, Config_Error.Files)
}

sample_loaded_prefs :: proc(a: mem.Allocator) -> storage.Preferences {
	clone :: proc(s: string, a: mem.Allocator) -> string {
		out, _ := strings.clone(s, a)
		return out
	}
	p: storage.Preferences
	p.files = make([]storage.File_Tuple, 1, a)
	p.files[0] = storage.File_Tuple{source_tag = storage.SRC_TAG_CLAUDE, path = clone("/tmp/sw/a.jsonl", a)}
	p.enabled_mask = storage.SRC_BIT_CLAUDE
	p.has_budget = true
	p.budget_cents = 500
	p.cycle_tag = storage.CYCLE_TAG_DAILY
	p.refresh_secs = 45
	p.pie_mask = 1
	p.ratio_mask = 1
	p.show_cost = true
	p.names = make([]storage.Name_Pair, 1, a)
	p.names[0] = storage.Name_Pair{directory = clone("/work/proj", a), label = clone("Stored", a)}
	p.directories = make([]string, 1, a)
	p.directories[0] = clone("/work/proj", a)
	return p
}

@(test)
test_merge_precedence :: proc(t: ^testing.T) {
	a := context.allocator
	loaded := sample_loaded_prefs(a)
	defer storage.destroy_preferences(&loaded, a)

	// Defaults < stored: no CLI fields keeps everything stored.
	o1, _ := parse_options([]string{"--state-dir", "/tmp/sw"}, a)
	defer destroy_options(&o1)
	cfg1, s1, names1, dirs1, changed1, me1 := merge_startup(&o1, &loaded, a)
	testing.expect_value(t, me1, Config_Error.None)
	testing.expect(t, !changed1)
	testing.expect_value(t, s1.refresh_secs, u32(45))
	testing.expect_value(t, s1.budget_cents, u64(500))
	testing.expect_value(t, len(dirs1), 1)
	defer destroy_config(&cfg1)
	defer free_names_dirs(names1, dirs1, a)

	// CLI wins per-field; identical selection preserves enabled/dirs.
	o2, _ := parse_options([]string{
		"--state-dir", "/tmp/sw",
		"--claude", "/tmp/sw/a.jsonl",
		"--refresh", "90", "--cycle", "weekly",
		"--name", "/work/proj", "  Renamed  ",
		"--name", "/work/other", "Other",
	}, a)
	defer destroy_options(&o2)
	cfg2, s2, names2, dirs2, changed2, me2 := merge_startup(&o2, &loaded, a)
	testing.expect_value(t, me2, Config_Error.None)
	testing.expect(t, changed2)
	testing.expect_value(t, s2.refresh_secs, u32(90))
	testing.expect_value(t, s2.cycle, Cycle_Kind.Weekly)
	testing.expect_value(t, s2.budget_cents, u64(500)) // stored survives
	testing.expect_value(t, s2.enabled_mask, u32(SRC_CLAUDE_BIT))
	testing.expect_value(t, len(dirs2), 1) // identical selection keeps filters
	testing.expect_value(t, len(names2), 2)
	testing.expect_value(t, names2[0].directory, "/work/other") // sorted by directory
	found_renamed := false
	for n in names2 { if n.directory == "/work/proj" && n.label == "Renamed" { found_renamed = true } }
	testing.expect(t, found_renamed) // trimmed CLI label wins
	defer destroy_config(&cfg2)
	defer free_names_dirs(names2, dirs2, a)

	// Blank label deletes the name; changed selection resets enabled
	// to all kinds and clears stale filters.
	o3, _ := parse_options([]string{
		"--state-dir", "/tmp/sw",
		"--codex", "/tmp/sw/b.jsonl",
		"--name", "/work/proj", "   ",
	}, a)
	defer destroy_options(&o3)
	cfg3, s3, names3, dirs3, changed3, me3 := merge_startup(&o3, &loaded, a)
	testing.expect_value(t, me3, Config_Error.None)
	testing.expect(t, changed3)
	testing.expect_value(t, s3.enabled_mask, u32(SRC_CODEX_BIT))
	testing.expect_value(t, len(names3), 0)
	testing.expect_value(t, len(dirs3), 0)
	defer destroy_config(&cfg3)
	defer free_names_dirs(names3, dirs3, a)

	// Control-character label rejected before trimming (N5).
	o4, _ := parse_options([]string{
		"--state-dir", "/tmp/sw",
		"--name", "/work/proj", "bad\nlabel",
	}, a)
	defer destroy_options(&o4)
	_, _, _, _, _, me4 := merge_startup(&o4, &loaded, a)
	testing.expect_value(t, me4, Config_Error.Usage)

	// --all-directories clears the stored filter set.
	o5, _ := parse_options([]string{"--state-dir", "/tmp/sw", "--all-directories"}, a)
	defer destroy_options(&o5)
	cfg5, _, names5, dirs5, _, me5 := merge_startup(&o5, &loaded, a)
	testing.expect_value(t, me5, Config_Error.None)
	testing.expect_value(t, len(dirs5), 0)
	defer destroy_config(&cfg5)
	defer free_names_dirs(names5, dirs5, a)
}

@(test)
test_query_projection_checked :: proc(t: ^testing.T) {
	proj: Projection
	proj.sel_start = SW.Instant{secs = 0}
	proj.sel_end = SW.Instant{secs = 30 * 86400}
	proj.cell_count = 3
	mk :: proc(ord: i64, agent: string, inp, outp: u64) -> Cell {
		c: Cell
		c.date_ordinal = ord
		copy(c.agent[:], agent)
		c.agent_len = u8(len(agent))
		c.input = inp
		c.output = outp
		c.total_tokens = inp + outp
		d, _ := SW.decimal_make(100, 12, false)
		c.cost = d
		return c
	}
	proj.cells[0] = mk(0, "claude", 10, 5)
	proj.cells[1] = mk(1, "claude", 20, 5)
	proj.cells[2] = mk(1, "codex", 7, 3)
	tot, ok := query_projection(&proj, 0, 30, SRC_CLAUDE_BIT)
	testing.expect(t, ok && tot.input == 30 && tot.output == 10 && tot.cells == 2)
	tot2, ok2 := query_projection(&proj, 1, 2, SRC_ALL_BITS)
	testing.expect(t, ok2 && tot2.input == 27 && tot2.cells == 2)
	_, ok3 := query_projection(&proj, 5, 5, SRC_ALL_BITS)
	testing.expect(t, !ok3)
	_, ok4 := query_projection(&proj, -1, 2, SRC_ALL_BITS)
	testing.expect(t, !ok4)
	_, ok5 := query_projection(&proj, 0, 31, SRC_ALL_BITS)
	testing.expect(t, !ok5)
	_, ok6 := query_projection(&proj, 0, 30, 0)
	testing.expect(t, !ok6)
	// split additivity: [0,1) + [1,30) == [0,30)
	a1, _ := query_projection(&proj, 0, 1, SRC_ALL_BITS)
	a2, _ := query_projection(&proj, 1, 30, SRC_ALL_BITS)
	testing.expect(t, a1.input + a2.input == tot.input + 7) // tot was claude-only; sanity below
	full, _ := query_projection(&proj, 0, 30, SRC_ALL_BITS)
	testing.expect(t, full.input == a1.input + a2.input && full.output == a1.output + a2.output)
}

@(test)
test_clip_utf8_boundary :: proc(t: ^testing.T) {
	// 200-byte label of 2-byte runes clipped at 160 must stay valid.
	long := strings.repeat("é", 100, context.temp_allocator)
	clipped := clip_utf8(long, MAX_REASON_BYTES)
	testing.expect_value(t, len(clipped), 160)
	for _ in clipped { /* valid iteration */ }
	testing.expect_value(t, clip_utf8("abc", 160), "abc")
	testing.expect_value(t, len(clip_utf8(strings.repeat("a", 200, context.temp_allocator), 160)), 160)
}
