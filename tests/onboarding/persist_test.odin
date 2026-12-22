package onboarding_test

import "core:mem"
import "core:os"
import "core:testing"
import p "core:sys/posix"
import gauge "../../odin/gauge_app"
import onb "../../odin/gauge_app/onboarding"
import S "../../odin/usage_sources"

// Saves one Claude log through the real dialog flow and returns the
// session-holding result.
save_claude :: proc(t: ^testing.T, f: Fixture, log: string) -> onb.Result {
	s := claude_only(log)
	r := launch(f, &s)
	testing.expect_value(t, r.status, onb.Status.Ready)
	return r
}

bytes_of_state :: proc(t: ^testing.T, f: Fixture) -> string {
	data, ok := read_file(state_file(f))
	testing.expect(t, ok)
	copy_ := make([]u8, len(data), context.temp_allocator)
	copy(copy_, data)
	return string(copy_)
}

encoded :: proc(rev: u32, entries: []onb.Entry, limits := "") -> []u8 {
	data, ok := onb.encode(onb.Selection{revision = rev, entries = entries, limits = limits}, context.temp_allocator)
	if !ok { return nil }
	return data
}

// ---- duplicate launch and lease reuse -------------------------------------------------

@(test)
duplicate_launch_is_busy_and_changes_nothing :: proc(t: ^testing.T) {
	f := fixture(t)
	log := make_log(t, f, "claude.jsonl")
	first := save_claude(t, f, log)
	before := bytes_of_state(t, f)

	never := Script{}
	second := launch(f, &never)
	testing.expect_value(t, second.status, onb.Status.Busy)
	testing.expect(t, second.session == nil)
	testing.expect_value(t, never.choose_calls + never.open_calls, 0)
	testing.expect_value(t, bytes_of_state(t, f), before)

	// Releasing the lease (host closes it last) lets the next launch in.
	onb.destroy_result(&first)
	third := launch(f, &never)
	defer onb.destroy_result(&third)
	testing.expect_value(t, third.status, onb.Status.Ready)
	testing.expect_value(t, never.choose_calls + never.open_calls, 0)
}

// ---- corruption, unrecognized data and recovery -----------------------------------------

@(test)
unrecognized_state_is_preserved_and_never_replaced :: proc(t: ^testing.T) {
	f := fixture(t)
	testing.expect(t, mkdirs(f.state_dir))
	_ = p.chmod(cstr(f.state_dir), p.mode_t{.IRUSR, .IWUSR, .IXUSR})
	foreign_bytes := []u8{'n', 'o', 't', ' ', 'o', 'u', 'r', 's', '\n'}
	testing.expect(t, write_file(state_file(f), foreign_bytes))
	sentinel := in_state(f, "unrelated.txt")
	testing.expect(t, write_file(sentinel, foreign_bytes))

	never := Script{}
	r := launch(f, &never)
	testing.expect_value(t, r.status, onb.Status.Invalid)
	testing.expect_value(t, r.reason, onb.Reason.Unrecognized_State)
	testing.expect_value(t, never.choose_calls + never.open_calls, 0)
	got, _ := read_file(state_file(f))
	testing.expect_value(t, string(got), string(foreign_bytes))
	other, _ := read_file(sentinel)
	testing.expect_value(t, string(other), string(foreign_bytes))

	// A future version is also left alone.
	future := []u8{'G', 'A', 'U', 'G', 'E', 'S', 'R', 'C', 2, 0, 0, 0, 1}
	testing.expect(t, replace_file(state_file(f), future))
	r = launch(f, &never)
	testing.expect_value(t, r.status, onb.Status.Invalid)
	got, _ = read_file(state_file(f))
	testing.expect_value(t, string(got), string(future))
}

@(test)
damaged_state_needs_explicit_recovery_and_cancel_preserves_it :: proc(t: ^testing.T) {
	f := fixture(t)
	log := make_log(t, f, "claude.jsonl")
	testing.expect(t, mkdirs(f.state_dir))
	_ = p.chmod(cstr(f.state_dir), p.mode_t{.IRUSR, .IWUSR, .IXUSR})
	damaged := []u8{'G', 'A', 'U', 'G', 'E', 'S', 'R', 'C', 1, 0, 0, 0, 7, 0, 3, 99}
	testing.expect(t, write_file(state_file(f), damaged))

	// Cancel (and Retry) never touch the bytes.
	s := Script{choices = []int{DMG_RETRY, DMG_RETRY, DMG_CANCEL}}
	r := launch(f, &s)
	testing.expect_value(t, r.status, onb.Status.Cancelled)
	testing.expect_value(t, s.choose_calls, 3)
	got, _ := read_file(state_file(f))
	testing.expect_value(t, string(got), string(damaged))

	// Start Fresh replaces only the damaged record and advances its revision.
	fresh := Script{
		choices = []int{DMG_FRESH, CONSENT_CONTINUE, PROV_CLAUDE, ADD_CONTINUE, LIM_SKIP, REV_SAVE},
		files = []Reply{picked(log)},
	}
	r = launch(f, &fresh)
	defer onb.destroy_result(&r)
	testing.expect_value(t, r.status, onb.Status.Ready)
	testing.expect_value(t, r.revision, u32(8))

	// Relaunch reads the recovered record.
	q := Script{}
	again := launch(f, &q)
	testing.expect_value(t, again.status, onb.Status.Busy) // r still holds the lease
	onb.destroy_result(&r)
	again = launch(f, &q)
	defer onb.destroy_result(&again)
	testing.expect_value(t, again.status, onb.Status.Ready)
	testing.expect_value(t, again.revision, u32(8))
}

@(test)
saved_selection_whose_source_vanished_is_recoverable_not_silently_replaced :: proc(t: ^testing.T) {
	f := fixture(t)
	good := make_log(t, f, "claude.jsonl")
	testing.expect(t, mkdirs(f.state_dir))
	_ = p.chmod(cstr(f.state_dir), p.mode_t{.IRUSR, .IWUSR, .IXUSR})
	gone := fmt_path(f, "logs/moved-away.jsonl")
	rec := encoded(3, []onb.Entry{{provider = .Claude, path = gone}})
	testing.expect(t, write_file(state_file(f), rec))

	s := Script{choices = []int{DMG_CANCEL}}
	r := launch(f, &s)
	testing.expect_value(t, r.status, onb.Status.Cancelled)
	got, _ := read_file(state_file(f))
	testing.expect_value(t, string(got), string(rec))

	fresh := Script{
		choices = []int{DMG_FRESH, CONSENT_CONTINUE, PROV_CLAUDE, ADD_CONTINUE, LIM_SKIP, REV_SAVE},
		files = []Reply{picked(good)},
	}
	r = launch(f, &fresh)
	defer onb.destroy_result(&r)
	testing.expect_value(t, r.status, onb.Status.Ready)
	testing.expect_value(t, r.revision, u32(4))
}

@(test)
unsafe_state_entries_are_rejected_without_modification :: proc(t: ^testing.T) {
	f := fixture(t)
	log := make_log(t, f, "claude.jsonl")
	testing.expect(t, mkdirs(f.state_dir))
	_ = p.chmod(cstr(f.state_dir), p.mode_t{.IRUSR, .IWUSR, .IXUSR})
	rec := encoded(1, []onb.Entry{{provider = .Claude, path = log}})

	// A symlink in place of the record.
	target := fmt_path(f, "elsewhere.bin")
	testing.expect(t, write_file(target, rec))
	testing.expect(t, os.symlink(target, state_file(f)) == nil)
	never := Script{}
	r := launch(f, &never)
	testing.expect_value(t, r.status, onb.Status.Invalid)
	testing.expect_value(t, r.reason, onb.Reason.Unsafe_State)
	testing.expect_value(t, never.choose_calls + never.open_calls, 0)
	got, _ := read_file(target)
	testing.expect_value(t, string(got), string(rec))
}

@(test)
loose_permissions_and_extra_links_on_state_are_unsafe :: proc(t: ^testing.T) {
	f := fixture(t)
	log := make_log(t, f, "claude.jsonl")
	testing.expect(t, mkdirs(f.state_dir))
	_ = p.chmod(cstr(f.state_dir), p.mode_t{.IRUSR, .IWUSR, .IXUSR})
	rec := encoded(1, []onb.Entry{{provider = .Claude, path = log}})
	testing.expect(t, write_file(state_file(f), rec))
	_ = p.chmod(cstr(state_file(f)), p.mode_t{.IRUSR, .IWUSR, .IRGRP})
	never := Script{}
	r := launch(f, &never)
	testing.expect_value(t, r.status, onb.Status.Invalid)
	testing.expect_value(t, r.reason, onb.Reason.Unsafe_State)

	_ = p.chmod(cstr(state_file(f)), p.mode_t{.IRUSR, .IWUSR})
	testing.expect(t, p.link(cstr(state_file(f)), cstr(fmt_path(f, "hardlink.bin"))) == .OK)
	r = launch(f, &never)
	testing.expect_value(t, r.status, onb.Status.Invalid)
	testing.expect_value(t, r.reason, onb.Reason.Unsafe_State)
}

@(test)
loose_state_directory_and_symlinked_ancestors_fail_closed :: proc(t: ^testing.T) {
	f := fixture(t)
	testing.expect(t, mkdirs(f.state_dir))
	_ = p.chmod(cstr(f.state_dir), p.mode_t{.IRUSR, .IWUSR, .IXUSR, .IRGRP, .IXGRP})
	never := Script{}
	r := launch(f, &never)
	testing.expect_value(t, r.status, onb.Status.IO)
	testing.expect_value(t, never.choose_calls, 0)

	// Application Support itself reached through a symlink.
	g := fixture(t)
	real_dir := fmt_path(g, "real-support")
	testing.expect(t, mkdirs(real_dir))
	link := fmt_path(g, "linked-support")
	testing.expect(t, os.symlink(real_dir, link) == nil)
	g.te.support = link
	r = launch(g, &never)
	testing.expect_value(t, r.status, onb.Status.IO)
	testing.expect(t, !exists(fmt_path(g, "real-support/Gauge")) || only_empty_dir(fmt_path(g, "real-support/Gauge")))
}

only_empty_dir :: proc(path: string) -> bool {
	return len(list_dir(path)) == 0
}

@(test)
location_failures_fail_closed_without_cwd_fallback :: proc(t: ^testing.T) {
	f := fixture(t)
	never := Script{}
	// No provider at all.
	r := onb.resolve(nil, context.allocator, dialogs_of(&never), onb.Env{})
	testing.expect_value(t, r.status, onb.Status.Invalid)
	testing.expect_value(t, r.reason, onb.Reason.Location)
	// Relative or traversing locations.
	for bad in ([]string{"relative/support", "/a/../b", ""}) {
		f.te.support = bad
		r = launch(f, &never)
		testing.expect_value(t, r.status, onb.Status.Invalid)
		testing.expect_value(t, r.reason, onb.Reason.Location)
	}
	testing.expect_value(t, never.choose_calls, 0)
}

// ---- stale writes, reload, change, reset -------------------------------------------------

@(test)
stale_write_after_external_change_is_rejected :: proc(t: ^testing.T) {
	f := fixture(t)
	a := make_log(t, f, "a.jsonl")
	b := make_log(t, f, "b.jsonl")
	r := save_claude(t, f, a)
	defer onb.destroy_result(&r)

	// An out-of-protocol editor replaces the owned record.
	external := encoded(5, []onb.Entry{{provider = .Codex, path = b}})
	testing.expect(t, replace_file(state_file(f), external))

	s := Script{
		choices = []int{ADD_ANOTHER, PROV_CODEX, ADD_CONTINUE, REV_SAVE},
		files = []Reply{picked(b)},
	}
	c := onb.change_sources(r.session, context.allocator, dialogs_of(&s))
	testing.expect_value(t, c.status, onb.Status.Stale)
	got, _ := read_file(state_file(f))
	testing.expect_value(t, string(got), string(external))
	testing.expect(t, only_managed_entries(f))

	// The still-active config is untouched, and reload adopts the external one.
	testing.expect_value(t, len(r.config.files), 1)
	rl := onb.reload(r.session, context.allocator)
	defer gauge.destroy_config(&rl.config)
	testing.expect_value(t, rl.status, onb.Status.Ready)
	testing.expect_value(t, rl.revision, u32(5))
	testing.expect_value(t, rl.config.files[0].path, b)
	testing.expect_value(t, rl.config.files[0].source, S.Source.Codex)
}

@(test)
approved_change_publishes_once_and_reload_sees_it :: proc(t: ^testing.T) {
	f := fixture(t)
	a := make_log(t, f, "a.jsonl")
	b := make_log(t, f, "b.jsonl")
	r := save_claude(t, f, a)
	defer onb.destroy_result(&r)

	// Cancel leaves everything.
	before := bytes_of_state(t, f)
	cancel := Script{choices = []int{ADD_CANCEL}}
	c := onb.change_sources(r.session, context.allocator, dialogs_of(&cancel))
	testing.expect_value(t, c.status, onb.Status.Cancelled)
	testing.expect_value(t, bytes_of_state(t, f), before)

	s := Script{
		choices = []int{ADD_ANOTHER, PROV_CODEX, ADD_CONTINUE, REV_SAVE},
		files = []Reply{picked(b)},
	}
	c = onb.change_sources(r.session, context.allocator, dialogs_of(&s))
	defer gauge.destroy_config(&c.config)
	testing.expect_value(t, c.status, onb.Status.Ready)
	testing.expect_value(t, c.revision, u32(2))
	testing.expect_value(t, len(c.config.files), 2)
	testing.expect(t, c.session == nil) // lease stays solely with the caller
	testing.expect(t, bytes_of_state(t, f) != before)

	// A second approved change continues from the new revision.
	// The seeded rate limits decision is kept, so Continue goes to review.
	again := Script{choices = []int{ADD_BACK, ADD_CONTINUE, REV_SAVE}}
	c2 := onb.change_sources(r.session, context.allocator, dialogs_of(&again))
	defer gauge.destroy_config(&c2.config)
	testing.expect_value(t, c2.status, onb.Status.Ready)
	testing.expect_value(t, c2.revision, u32(3))
	testing.expect_value(t, len(c2.config.files), 1)
}

@(test)
failed_reload_keeps_session_and_recovers_after_correction :: proc(t: ^testing.T) {
	f := fixture(t)
	a := make_log(t, f, "a.jsonl")
	r := save_claude(t, f, a)
	defer onb.destroy_result(&r)
	good := bytes_of_state(t, f)

	bad := []u8{'G', 'A', 'U', 'G', 'E', 'S', 'R', 'C', 1, 0, 0, 0, 9, 0}
	testing.expect(t, replace_file(state_file(f), bad))
	rl := onb.reload(r.session, context.allocator)
	testing.expect_value(t, rl.status, onb.Status.Invalid)
	testing.expect_value(t, rl.reason, onb.Reason.Damaged_State)
	testing.expect_value(t, len(r.config.files), 1) // active config unchanged
	got, _ := read_file(state_file(f))
	testing.expect_value(t, string(got), string(bad)) // bytes untouched

	testing.expect(t, replace_file(state_file(f), bytes(good)))
	rl = onb.reload(r.session, context.allocator)
	defer gauge.destroy_config(&rl.config)
	testing.expect_value(t, rl.status, onb.Status.Ready)
	testing.expect_value(t, rl.revision, u32(1))
}

@(test)
reset_command_removes_only_the_recognized_owned_record :: proc(t: ^testing.T) {
	f := fixture(t)
	a := make_log(t, f, "a.jsonl")
	r := save_claude(t, f, a)
	defer onb.destroy_result(&r)
	sentinel := in_state(f, "unrelated.txt")
	testing.expect(t, write_file(sentinel, bytes("keep")))

	no := Script{choices = []int{1}}
	c := onb.reset_selection(r.session, context.allocator, dialogs_of(&no))
	testing.expect_value(t, c.status, onb.Status.Cancelled)
	testing.expect(t, exists(state_file(f)))

	// A record replaced behind our back is not ours to remove.
	foreign_bytes := []u8{'x', 'y', 'z'}
	testing.expect(t, replace_file(state_file(f), foreign_bytes))
	yes := Script{choices = []int{0}}
	c = onb.reset_selection(r.session, context.allocator, dialogs_of(&yes))
	testing.expect_value(t, c.status, onb.Status.Stale)
	got, _ := read_file(state_file(f))
	testing.expect_value(t, string(got), string(foreign_bytes))

	// Put an owned record back through the lease holder's view and reset it.
	fresh := encoded(1, []onb.Entry{{provider = .Claude, path = a}})
	testing.expect(t, replace_file(state_file(f), fresh))
	rl := onb.reload(r.session, context.allocator)
	gauge.destroy_config(&rl.config)
	testing.expect_value(t, rl.status, onb.Status.Ready)
	yes_again := Script{choices = []int{0}}
	c = onb.reset_selection(r.session, context.allocator, dialogs_of(&yes_again))
	testing.expect_value(t, c.status, onb.Status.Reset)
	testing.expect(t, !exists(state_file(f)))
	testing.expect(t, exists(sentinel))

	// After a reset a new selection can be made through the same lease.
	s := claude_only(a)
	s.choices = []int{CONSENT_CONTINUE, PROV_CLAUDE, ADD_CONTINUE, LIM_SKIP, REV_SAVE}
	n := onb.change_sources(r.session, context.allocator, dialogs_of(&s))
	defer gauge.destroy_config(&n.config)
	testing.expect_value(t, n.status, onb.Status.Ready)
	testing.expect_value(t, n.revision, u32(1))
}

// ---- injected write, sync and rename failures --------------------------------------------

@(test)
precommit_failures_preserve_prior_bytes_and_leave_no_temporaries :: proc(t: ^testing.T) {
	steps := []onb.Step{.Create_Temp, .Write, .Sync_File, .Publish}
	for step in steps {
		// First selection fails: nothing is published.
		f := fixture(t)
		log := make_log(t, f, "a.jsonl")
		f.te.fault = step
		f.te.armed = true
		s := claude_only(log)
		r := launch(f, &s)
		testing.expect_value(t, r.status, onb.Status.IO)
		testing.expect(t, f.te.hits > 0)
		testing.expect(t, !exists(state_file(f)))
		testing.expect(t, only_managed_entries(f))

		// Update fails: previous bytes survive and the selection is live.
		f.te.armed = false
		ok := save_claude(t, f, log)
		before := bytes_of_state(t, f)
		other := make_log(t, f, "b.jsonl")
		f.te.armed = true
		c := Script{
			choices = []int{ADD_ANOTHER, PROV_CODEX, ADD_CONTINUE, REV_SAVE},
			files = []Reply{picked(other)},
		}
		cr := onb.change_sources(ok.session, context.allocator, dialogs_of(&c))
		testing.expect_value(t, cr.status, onb.Status.IO)
		testing.expect_value(t, cr.reason, onb.Reason.Publish)
		testing.expect_value(t, bytes_of_state(t, f), before)
		testing.expect(t, only_managed_entries(f))
		testing.expect_value(t, len(ok.config.files), 1)
		f.te.armed = false
		onb.destroy_result(&ok)
	}
}

@(test)
directory_sync_failure_reports_uncertain_durability_after_commit :: proc(t: ^testing.T) {
	f := fixture(t)
	log := make_log(t, f, "a.jsonl")
	f.te.fault = .Sync_Dir
	f.te.armed = true
	s := claude_only(log)
	r := launch(f, &s)
	defer onb.destroy_result(&r)
	testing.expect_value(t, r.status, onb.Status.Ready)
	testing.expect(t, r.durability_uncertain)
	testing.expect(t, exists(state_file(f)))
}

// ---- allocation failure at every allocation -----------------------------------------------

@(test)
allocation_failure_at_every_point_leaks_nothing_and_never_half_publishes :: proc(t: ^testing.T) {
	limit := 600
	completed := false
	for n in 0 ..< limit {
		f := fixture(t)
		log := make_log(t, f, "a.jsonl")
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fa := Fail_Alloc{backing = mem.tracking_allocator(&track), remaining = n}
		a := mem.Allocator{procedure = fail_alloc_proc, data = &fa}
		s := claude_only(log)
		r := onb.resolve(nil, a, dialogs_of(&s), env_of(f))
		status := r.status
		published := exists(state_file(f))
		onb.destroy_result(&r)
		leaks := len(track.allocation_map)
		bad := len(track.bad_free_array)
		mem.tracking_allocator_destroy(&track)
		testing.expectf(t, leaks == 0 && bad == 0, "allocation budget %d leaked %d, bad frees %d", n, leaks, bad)
		if status == .Ready {
			testing.expectf(t, published, "budget %d ready without a record", n)
		} else {
			testing.expectf(t, !published, "budget %d status %v published anyway", n, status)
		}
		if !fa.failed {
			completed = true
			testing.expect_value(t, status, onb.Status.Ready)
			break
		}
	}
	testing.expect(t, completed)
}

@(test)
allocation_failure_while_loading_saved_state_leaks_nothing :: proc(t: ^testing.T) {
	f := fixture(t)
	log := make_log(t, f, "a.jsonl")
	r0 := save_claude(t, f, log)
	onb.destroy_result(&r0)
	before := bytes_of_state(t, f)
	completed := false
	for n in 0 ..< 400 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fa := Fail_Alloc{backing = mem.tracking_allocator(&track), remaining = n}
		a := mem.Allocator{procedure = fail_alloc_proc, data = &fa}
		never := Script{}
		r := onb.resolve(nil, a, dialogs_of(&never), env_of(f))
		status := r.status
		onb.destroy_result(&r)
		testing.expectf(t, len(track.allocation_map) == 0 && len(track.bad_free_array) == 0, "budget %d leaked", n)
		mem.tracking_allocator_destroy(&track)
		testing.expect_value(t, bytes_of_state(t, f), before)
		if !fa.failed {
			completed = true
			testing.expect_value(t, status, onb.Status.Ready)
			break
		}
		testing.expect(t, status != .Ready)
	}
	testing.expect(t, completed)
}

// ---- audit resolution: ownership, recovery, hardening ----------------------------------------

@(test)
change_sources_never_hands_the_session_to_destroy_result :: proc(t: ^testing.T) {
	f := fixture(t)
	a := make_log(t, f, "a.jsonl")
	b := make_log(t, f, "b.jsonl")
	r := save_claude(t, f, a)
	defer onb.destroy_result(&r)

	s := Script{
		choices = []int{ADD_ANOTHER, PROV_CODEX, ADD_CONTINUE, REV_SAVE},
		files = []Reply{picked(b)},
	}
	c := onb.change_sources(r.session, context.allocator, dialogs_of(&s))
	testing.expect_value(t, c.status, onb.Status.Ready)
	testing.expect(t, c.session == nil)
	onb.destroy_result(&c) // must not close r.session

	// The session is still open and usable.
	rl := onb.reload(r.session, context.allocator)
	defer gauge.destroy_config(&rl.config)
	testing.expect_value(t, rl.status, onb.Status.Ready)
	testing.expect_value(t, len(rl.config.files), 2)

	cancel := Script{choices = []int{ADD_CANCEL}}
	c = onb.change_sources(r.session, context.allocator, dialogs_of(&cancel))
	testing.expect_value(t, c.status, onb.Status.Cancelled)
	onb.destroy_result(&c)
}

@(test)
vanished_saved_file_is_repairable_in_change_sources :: proc(t: ^testing.T) {
	f := fixture(t)
	a := make_log(t, f, "a.jsonl")
	b := make_log(t, f, "b.jsonl")
	r := save_claude(t, f, a)
	defer onb.destroy_result(&r)
	s := Script{
		choices = []int{ADD_ANOTHER, PROV_CODEX, ADD_CONTINUE, REV_SAVE},
		files = []Reply{picked(b)},
	}
	c := onb.change_sources(r.session, context.allocator, dialogs_of(&s))
	gauge.destroy_config(&c.config)
	testing.expect_value(t, c.status, onb.Status.Ready)
	testing.expect_value(t, c.revision, u32(2))

	testing.expect(t, p.unlink(cstr(b)) == .OK)
	// The draft is seeded with the surviving file only; limits are re-asked.
	fix := Script{choices = []int{ADD_CONTINUE, LIM_SKIP, REV_SAVE}}
	n := onb.change_sources(r.session, context.allocator, dialogs_of(&fix))
	defer gauge.destroy_config(&n.config)
	testing.expect_value(t, n.status, onb.Status.Ready)
	testing.expect_value(t, n.revision, u32(3))
	testing.expect_value(t, len(n.config.files), 1)
	testing.expect_value(t, n.config.files[0].path, a)
}

@(test)
other_damage_is_still_refused_by_change_sources :: proc(t: ^testing.T) {
	f := fixture(t)
	a := make_log(t, f, "a.jsonl")
	r := save_claude(t, f, a)
	defer onb.destroy_result(&r)
	other := make_log(t, f, "other.jsonl")
	testing.expect(t, p.unlink(cstr(a)) == .OK)
	testing.expect(t, p.symlink(cstr(other), cstr(a)) == .OK)
	s := Script{}
	c := onb.change_sources(r.session, context.allocator, dialogs_of(&s))
	testing.expect_value(t, c.status, onb.Status.Invalid)
	testing.expect_value(t, c.reason, onb.Reason.Damaged_State)
	testing.expect_value(t, s.choose_calls, 0)
}

@(test)
start_fresh_resets_a_damaged_record_at_the_maximum_revision :: proc(t: ^testing.T) {
	f := fixture(t)
	log := make_log(t, f, "claude.jsonl")
	testing.expect(t, mkdirs(f.state_dir))
	_ = p.chmod(cstr(f.state_dir), p.mode_t{.IRUSR, .IWUSR, .IXUSR})
	damaged := []u8{'G', 'A', 'U', 'G', 'E', 'S', 'R', 'C', 1, 0xFF, 0xFF, 0xFF, 0xFF, 0, 3, 99}
	testing.expect(t, write_file(state_file(f), damaged))

	fresh := Script{
		choices = []int{DMG_FRESH, CONSENT_CONTINUE, PROV_CLAUDE, ADD_CONTINUE, LIM_SKIP, REV_SAVE},
		files = []Reply{picked(log)},
	}
	r := launch(f, &fresh)
	testing.expect_value(t, r.status, onb.Status.Ready)
	testing.expect_value(t, r.revision, u32(1))
	onb.destroy_result(&r)
	q := Script{}
	again := launch(f, &q)
	defer onb.destroy_result(&again)
	testing.expect_value(t, again.status, onb.Status.Ready)
	testing.expect_value(t, again.revision, u32(1))
}

@(test)
failed_removal_of_the_temporary_name_withdraws_the_first_publication :: proc(t: ^testing.T) {
	f := fixture(t)
	log := make_log(t, f, "a.jsonl")
	f.te.fault = .Unlink_Temp
	f.te.armed = true
	s := claude_only(log)
	r := launch(f, &s)
	testing.expect_value(t, r.status, onb.Status.IO)
	testing.expect(t, f.te.hits > 0)
	testing.expect(t, !exists(state_file(f)))
	testing.expect(t, only_managed_entries(f))
}

@(test)
state_directory_is_created_private_and_never_through_a_symlink :: proc(t: ^testing.T) {
	f := fixture(t)
	log := make_log(t, f, "a.jsonl")
	r := save_claude(t, f, log)
	onb.destroy_result(&r)
	testing.expect(t, mode_of(f.state_dir) & p.mode_t{.IRGRP, .IWGRP, .IXGRP, .IROTH, .IWOTH, .IXOTH} == {})

	// A symlink in place of the state directory is refused.
	g := fixture(t)
	elsewhere := fmt_path(g, "elsewhere")
	testing.expect(t, mkdirs(elsewhere))
	testing.expect(t, p.symlink(cstr(elsewhere), cstr(g.state_dir)) == .OK)
	s := Script{}
	r2 := launch(g, &s)
	testing.expect(t, r2.status != .Ready)
	testing.expect_value(t, s.choose_calls, 0)
	onb.destroy_result(&r2)
}
