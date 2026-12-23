package onboarding_test

import "core:fmt"
import "core:testing"
import gauge "../../odin/gauge_app"
import onb "../../odin/gauge_app/onboarding"

// Original failure mode: the .app with no arguments reached gauge.parse
// with nothing and failed with State_Dir. This is the regression anchor.
@(test)
empty_argv_still_fails_in_parser_but_resolves_with_consent :: proc(t: ^testing.T) {
	_, perr := gauge.parse({}, context.allocator)
	testing.expect_value(t, perr, gauge.Config_Error.State_Dir)

	f := fixture(t)
	log := make_log(t, f, "claude.jsonl")
	s := claude_only(log)
	r := launch(f, &s)
	defer onb.destroy_result(&r)
	testing.expect_value(t, r.status, onb.Status.Ready)
	testing.expect(t, !r.explicit)
	testing.expect(t, r.session != nil)
	testing.expect_value(t, r.revision, u32(1))
	testing.expect_value(t, len(r.config.files), 1)
	testing.expect_value(t, r.config.files[0].path, log)
	testing.expect_value(t, r.config.state_dir, f.state_dir)
	testing.expect(t, !s.bad_options && !s.missing_cancel && !s.exhausted)
	testing.expect(t, exists(state_file(f)))
	testing.expect(t, only_managed_entries(f))
}

@(test)
cancelled_first_launch_publishes_nothing :: proc(t: ^testing.T) {
	f := fixture(t)
	s := Script{choices = []int{CONSENT_CANCEL}}
	r := launch(f, &s)
	testing.expect_value(t, r.status, onb.Status.Cancelled)
	testing.expect(t, r.session == nil)
	testing.expect_value(t, s.open_calls, 0)
	testing.expect(t, !exists(state_file(f)))
	testing.expect(t, only_managed_entries(f))

	// The lease was released: an immediate relaunch can proceed.
	log := make_log(t, f, "claude.jsonl")
	s2 := claude_only(log)
	r2 := launch(f, &s2)
	defer onb.destroy_result(&r2)
	testing.expect_value(t, r2.status, onb.Status.Ready)
}

@(test)
cancel_at_every_later_step_never_publishes :: proc(t: ^testing.T) {
	f := fixture(t)
	log := make_log(t, f, "claude.jsonl")
	limits := make_log(t, f, "limits.json")
	scripts := [][]int{
		{CONSENT_CONTINUE, PROV_CANCEL},
		{CONSENT_CONTINUE, PROV_CLAUDE, ADD_CANCEL},
		{CONSENT_CONTINUE, PROV_CLAUDE, ADD_CONTINUE, LIM_CANCEL},
		{CONSENT_CONTINUE, PROV_CLAUDE, ADD_CONTINUE, LIM_SKIP, REV_CANCEL},
		{CONSENT_CONTINUE, PROV_CLAUDE, ADD_CONTINUE, LIM_CHOOSE, REV_CANCEL},
	}
	for choices in scripts {
		s := Script{choices = choices, files = []Reply{picked(log), picked(limits)}}
		r := launch(f, &s)
		testing.expect_value(t, r.status, onb.Status.Cancelled)
		testing.expect(t, r.session == nil)
		testing.expect(t, !exists(state_file(f)))
	}
}

@(test)
back_and_start_over_edit_only_the_draft :: proc(t: ^testing.T) {
	f := fixture(t)
	a := make_log(t, f, "a.jsonl")
	b := make_log(t, f, "b.jsonl")
	// Add a, Back removes it, add b, Continue, Skip, Back (to limits), Back
	// (to the log menu), Start Over is exercised from review next.
	s := Script{
		choices = []int{
			CONSENT_CONTINUE,
			PROV_CLAUDE, ADD_BACK,
			PROV_CODEX, ADD_CONTINUE, LIM_SKIP, REV_BACK, LIM_BACK, ADD_CONTINUE, LIM_SKIP,
			REV_START_OVER,
			PROV_CLAUDE, ADD_CONTINUE, LIM_SKIP, REV_SAVE,
		},
		files = []Reply{picked(a), picked(b), picked(a)},
	}
	r := launch(f, &s)
	defer onb.destroy_result(&r)
	testing.expect_value(t, r.status, onb.Status.Ready)
	testing.expect_value(t, len(r.config.files), 1)
	testing.expect_value(t, r.config.files[0].path, a)
	testing.expect(t, !s.exhausted)
}

@(test)
picker_dismissal_leaves_draft_unchanged :: proc(t: ^testing.T) {
	f := fixture(t)
	a := make_log(t, f, "a.jsonl")
	s := Script{
		choices = []int{CONSENT_CONTINUE, PROV_CLAUDE, PROV_CLAUDE, ADD_CONTINUE, LIM_SKIP, REV_SAVE},
		files = []Reply{{status = .Dismissed}, picked(a)},
	}
	r := launch(f, &s)
	defer onb.destroy_result(&r)
	testing.expect_value(t, r.status, onb.Status.Ready)
	testing.expect_value(t, len(r.config.files), 1)
}

@(test)
multi_provider_save_with_limits_then_relaunch_without_callbacks :: proc(t: ^testing.T) {
	f := fixture(t)
	claude := make_log(t, f, "claude.jsonl")
	codex := make_log(t, f, "codex.jsonl")
	agy := make_agy(t, f, "0123ABCD-4567-89ab-cdef-0123456789AB", "transcript.jsonl")
	limits := make_log(t, f, "rate-limits.json")
	s := Script{
		choices = []int{
			CONSENT_CONTINUE,
			PROV_CLAUDE, ADD_ANOTHER, PROV_CODEX, ADD_ANOTHER, PROV_AGY, ADD_CONTINUE,
			LIM_CHOOSE, REV_SAVE,
		},
		files = []Reply{picked(claude), picked(codex), picked(agy), picked(limits)},
	}
	r := launch(f, &s)
	testing.expect_value(t, r.status, onb.Status.Ready)
	testing.expect(t, r.has_limits)
	testing.expect_value(t, len(r.config.files), 3)
	testing.expect_value(t, r.config.rate_limits, limits)
	testing.expect_value(t, r.config.files[2].conversation, "0123abcd-4567-89ab-cdef-0123456789ab")
	onb.destroy_result(&r)

	// Relaunch loads without prompting and reproduces the configuration.
	quiet := Script{}
	r2 := launch(f, &quiet)
	defer onb.destroy_result(&r2)
	testing.expect_value(t, r2.status, onb.Status.Ready)
	testing.expect_value(t, quiet.choose_calls + quiet.open_calls, 0)
	testing.expect_value(t, r2.revision, u32(1))
	testing.expect_value(t, len(r2.config.files), 3)
	testing.expect_value(t, r2.config.files[0].path, claude)
	testing.expect_value(t, r2.config.files[1].path, codex)
	testing.expect_value(t, r2.config.files[2].path, agy)
	testing.expect_value(t, r2.config.rate_limits, limits)
}

@(test)
skipped_limits_never_fall_back_to_implicit_rate_limits_json :: proc(t: ^testing.T) {
	f := fixture(t)
	log := make_log(t, f, "claude.jsonl")
	s := claude_only(log)
	r := launch(f, &s)
	testing.expect_value(t, r.status, onb.Status.Ready)
	testing.expect_value(t, r.config.rate_limits, "")
	testing.expect(t, !r.has_limits)
	onb.destroy_result(&r)

	// Even with a file named rate-limits.json present in the state
	// directory, a skipped selection exposes absence.
	testing.expect(t, write_file(in_state(f, "rate-limits.json"), bytes("{}")))
	q := Script{}
	r2 := launch(f, &q)
	defer onb.destroy_result(&r2)
	testing.expect_value(t, r2.status, onb.Status.Ready)
	testing.expect_value(t, r2.config.rate_limits, "")
	testing.expect(t, exists(in_state(f, "rate-limits.json")))
}

@(test)
record_holds_only_typed_paths :: proc(t: ^testing.T) {
	f := fixture(t)
	log := make_log(t, f, "claude.jsonl")
	s := claude_only(log)
	r := launch(f, &s)
	onb.destroy_result(&r)
	data, ok := read_file(state_file(f))
	testing.expect(t, ok)
	text := string(data)
	for needle in ([]string{"--state-dir", "--claude", "{}"}) {
		for i in 0 ..< max(0, len(text) - len(needle) + 1) {
			if text[i:i + len(needle)] == needle {
				testing.expectf(t, false, "record contains %q", needle)
			}
		}
	}
	m := mode_of(state_file(f))
	testing.expect(t, m & {.IRGRP, .IWGRP, .IROTH, .IWOTH} == {})
}

// Explicit arguments keep their priority: they go straight to gauge.parse,
// ignore saved state and never prompt, lock or persist.
@(test)
explicit_arguments_match_direct_parse_despite_saved_state :: proc(t: ^testing.T) {
	f := fixture(t)
	log := make_log(t, f, "claude.jsonl")
	s := claude_only(log)
	saved := launch(f, &s)
	onb.destroy_result(&saved)
	before, _ := read_file(state_file(f))
	snapshot := make([]u8, len(before), context.temp_allocator)
	copy(snapshot, before)

	other := make_log(t, f, "other.jsonl")
	elsewhere := fmt_path(f, "explicit-state")
	args := []string{"--state-dir", elsewhere, "--codex", other}
	direct, derr := gauge.parse(args, context.allocator)
	defer gauge.destroy_config(&direct)
	testing.expect_value(t, derr, gauge.Config_Error.None)

	never := Script{}
	r := onb.resolve(args, context.allocator, dialogs_of(&never), env_of(f))
	defer onb.destroy_result(&r)
	testing.expect_value(t, r.status, onb.Status.Ready)
	testing.expect(t, r.explicit)
	testing.expect(t, r.session == nil)
	testing.expect(t, same_config(direct, r.config))
	testing.expect_value(t, never.choose_calls + never.open_calls, 0)
	testing.expect(t, !exists(elsewhere)) // no lease, no directory

	after, _ := read_file(state_file(f))
	testing.expect_value(t, string(after), string(snapshot))

	bad_sets := [][]string{
		{"--bogus"},
		{"--claude"},
		{"--state-dir", elsewhere},
		{"--state-dir", "relative", "--claude", other},
		{"--state-dir", elsewhere, "--state-dir", elsewhere, "--claude", other},
		{"--state-dir", elsewhere, "--agy", "not-a-uuid"},
	}
	for bad in bad_sets {
		want, werr := gauge.parse(bad, context.allocator)
		if werr == .None { gauge.destroy_config(&want) }
		got := onb.resolve(bad, context.allocator, no_dialogs(), env_of(f))
		testing.expect_value(t, got.status, onb.Status.Invalid)
		testing.expect(t, got.explicit)
		testing.expect_value(t, got.parse_error, werr)
	}
}

@(test)
callback_contract_violations_abort_without_publishing :: proc(t: ^testing.T) {
	f := fixture(t)
	log := make_log(t, f, "claude.jsonl")

	// Unknown choice index.
	bogus := Script{bogus_index = 9}
	r := launch(f, &bogus)
	testing.expect_value(t, r.status, onb.Status.Invalid)
	testing.expect_value(t, r.reason, onb.Reason.Callback)

	// Negative index.
	neg := Script{bogus_index = -1}
	r = launch(f, &neg)
	testing.expect_value(t, r.status, onb.Status.Invalid)

	// Callback error (no scripted reply).
	empty := Script{}
	r = launch(f, &empty)
	testing.expect_value(t, r.status, onb.Status.Invalid)

	// Missing callbacks entirely.
	r = onb.resolve(nil, context.allocator, no_dialogs(), env_of(f))
	testing.expect_value(t, r.status, onb.Status.Invalid)

	// Oversized picker reply.
	long := make([]u8, 2049, context.temp_allocator)
	for i in 0 ..< len(long) { long[i] = 'a' }
	oversized := Script{
		choices = []int{CONSENT_CONTINUE, PROV_CLAUDE},
		files = []Reply{picked(string(long))},
	}
	r = launch(f, &oversized)
	testing.expect_value(t, r.status, onb.Status.Invalid)
	testing.expect_value(t, r.reason, onb.Reason.Callback)

	// Failed picker.
	failed := Script{choices = []int{CONSENT_CONTINUE, PROV_CLAUDE}, files = []Reply{{status = .Failed}}}
	r = launch(f, &failed)
	testing.expect_value(t, r.status, onb.Status.Invalid)

	// Never-ending dismissals stop after 1024 callbacks.
	// (Choice 0 is Continue on the consent menu and Claude on the log menu.)
	endless := Script{choices = []int{0}, files = []Reply{{status = .Dismissed}}, repeat_last = true}
	r = launch(f, &endless)
	testing.expect_value(t, r.status, onb.Status.Invalid)
	testing.expect_value(t, r.reason, onb.Reason.Callback_Limit)
	testing.expect_value(t, endless.choose_calls + endless.open_calls, onb.MAX_CALLBACKS)

	testing.expect(t, !exists(state_file(f)))
	_ = log
}

@(test)
rejected_picks_keep_the_menu_and_publish_nothing :: proc(t: ^testing.T) {
	f := fixture(t)
	good := make_log(t, f, "claude.jsonl")
	missing := fmt_path(f, "logs/missing.jsonl")
	dir_path := fmt_path(f, "logs")
	s := Script{
		choices = []int{CONSENT_CONTINUE, PROV_CLAUDE, PROV_CLAUDE, PROV_CLAUDE, PROV_CLAUDE, PROV_CLAUDE, ADD_CONTINUE, LIM_SKIP, REV_SAVE},
		files = []Reply{
			picked("relative/path.jsonl"),
			picked(missing),
			picked(dir_path),
			picked(fmt_path(f, "logs/../logs/claude.jsonl")),
			picked(good),
		},
	}
	r := launch(f, &s)
	defer onb.destroy_result(&r)
	testing.expect_value(t, r.status, onb.Status.Ready)
	testing.expect_value(t, len(r.config.files), 1)
	testing.expect_value(t, r.config.files[0].path, good)
}

@(test)
the_129th_file_shows_a_count_notice_and_keeps_the_draft :: proc(t: ^testing.T) {
	d := onb.draft_init(context.allocator)
	defer onb.draft_destroy(&d)
	for i in 0 ..< gauge.MAX_FILES {
		testing.expect_value(t, onb.draft_add(&d, .Claude, fmt.tprintf("/x/%d.jsonl", i)), onb.Draft_Add.Ok)
	}
	testing.expect_value(t, onb.draft_add(&d, .Claude, "/x/extra.jsonl"), onb.Draft_Add.Count)
	testing.expect_value(t, len(d.entries), gauge.MAX_FILES)

	// Through the dialogs: the 129th pick stays in the picker menu.
	f := fixture(t)
	n := gauge.MAX_FILES + 1
	choices := make([dynamic]int, 0, 2 * n + 4, context.temp_allocator)
	files := make([dynamic]Reply, 0, n, context.temp_allocator)
	append(&choices, CONSENT_CONTINUE, PROV_CLAUDE)
	for i in 0 ..< n {
		append(&files, picked(make_log(t, f, fmt.tprintf("l%d.jsonl", i))))
		if i + 1 < n { append(&choices, ADD_ANOTHER, PROV_CLAUDE) }
	}
	append(&choices, PROV_CANCEL)
	s := Script{choices = choices[:], files = files[:]}
	r := launch(f, &s)
	testing.expect_value(t, r.status, onb.Status.Cancelled)
	testing.expect_value(t, s.open_calls, n)
	testing.expect(t, !s.exhausted)
	testing.expect(t, !exists(state_file(f)))
}
