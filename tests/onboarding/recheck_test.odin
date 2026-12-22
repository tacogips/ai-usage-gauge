package onboarding_test

// Pre-scan gate for automatic sessions: the enabled selected files and the
// approved limits file are checked again, by metadata only, before reads.

import "core:mem"
import "core:testing"
import p "core:sys/posix"
import gauge "../../odin/gauge_app"
import onb "../../odin/gauge_app/onboarding"

@(test)
recheck_accepts_the_authorized_selection_and_ignores_disabled_sources :: proc(t: ^testing.T) {
	f := fixture(t)
	a := make_log(t, f, "a.jsonl")
	r := save_claude(t, f, a)
	defer onb.destroy_result(&r)
	mask := gauge.configured_mask(&r.config)
	testing.expect_value(t, onb.recheck_config(r.session, &r.config, mask, context.allocator), onb.File_Error.None)
	// Nothing enabled means nothing will be read, so nothing is checked.
	testing.expect(t, onb.recheck_config(r.session, &r.config, 0, context.allocator) == .None)
}

@(test)
recheck_rejects_a_log_that_was_replaced_or_removed_after_authorization :: proc(t: ^testing.T) {
	f := fixture(t)
	a := make_log(t, f, "a.jsonl")
	r := save_claude(t, f, a)
	defer onb.destroy_result(&r)
	mask := gauge.configured_mask(&r.config)

	// A symlink substituted at the selected path is never followed.
	target := make_log(t, f, "other.jsonl")
	testing.expect(t, p.unlink(cstr(a)) == .OK)
	testing.expect(t, p.symlink(cstr(target), cstr(a)) == .OK)
	testing.expect_value(t, onb.recheck_config(r.session, &r.config, mask, context.allocator), onb.File_Error.Unsafe)

	// A missing file is refused as well.
	testing.expect(t, p.unlink(cstr(a)) == .OK)
	testing.expect_value(t, onb.recheck_config(r.session, &r.config, mask, context.allocator), onb.File_Error.Missing)
}

@(test)
recheck_rejects_managed_file_aliases_and_unsafe_limits :: proc(t: ^testing.T) {
	f := fixture(t)
	a := make_log(t, f, "a.jsonl")
	r := save_claude(t, f, a)
	defer onb.destroy_result(&r)

	// The lock file can never be read as a limits file, by alias or hard link.
	lock := in_state(f, "gauge.lock")
	testing.expect(t, onb.recheck_limits(r.session, lock, context.allocator) != .None)
	alias := make_log(t, f, "alias-of-lock.json")
	testing.expect(t, p.unlink(cstr(alias)) == .OK)
	testing.expect(t, p.link(cstr(lock), cstr(alias)) == .OK)
	testing.expect_value(t, onb.recheck_limits(r.session, alias, context.allocator), onb.File_Error.Excluded)

	// A plain regular file passes; a symlink to it does not.
	plain := make_log(t, f, "limits.json")
	testing.expect_value(t, onb.recheck_limits(r.session, plain, context.allocator), onb.File_Error.None)
	link := fmt_path(f, "logs/limits-link.json")
	testing.expect(t, p.symlink(cstr(plain), cstr(link)) == .OK)
	testing.expect_value(t, onb.recheck_limits(r.session, link, context.allocator), onb.File_Error.Unsafe)
	testing.expect(t, onb.recheck_limits(r.session, "relative.json", context.allocator) == .Syntax)
}

@(test)
recheck_treats_a_missing_optional_limits_file_as_no_limits :: proc(t: ^testing.T) {
	f := fixture(t)
	a := make_log(t, f, "a.jsonl")
	lim := make_log(t, f, "limits.json")
	s := Script{
		choices = []int{CONSENT_CONTINUE, PROV_CLAUDE, ADD_CONTINUE, LIM_CHOOSE, REV_SAVE},
		files = []Reply{picked(a), picked(lim)},
	}
	r := launch(f, &s)
	defer onb.destroy_result(&r)
	testing.expect_value(t, r.status, onb.Status.Ready)
	testing.expect(t, r.config.limits_explicit)
	mask := gauge.configured_mask(&r.config)
	testing.expect_value(t, onb.recheck_config(r.session, &r.config, mask, context.allocator), onb.File_Error.None)

	// Unsafe limits fail closed.
	other := make_log(t, f, "other.json")
	testing.expect(t, p.unlink(cstr(lim)) == .OK)
	testing.expect(t, p.symlink(cstr(other), cstr(lim)) == .OK)
	testing.expect_value(t, onb.recheck_config(r.session, &r.config, mask, context.allocator), onb.File_Error.Unsafe)

	// A vanished one is tolerated, a vanished log is still Missing.
	testing.expect(t, p.unlink(cstr(lim)) == .OK)
	testing.expect_value(t, onb.recheck_config(r.session, &r.config, mask, context.allocator), onb.File_Error.None)
	testing.expect(t, p.unlink(cstr(a)) == .OK)
	testing.expect_value(t, onb.recheck_config(r.session, &r.config, mask, context.allocator), onb.File_Error.Missing)
}

@(test)
recheck_fails_closed_on_allocation_failure :: proc(t: ^testing.T) {
	f := fixture(t)
	a := make_log(t, f, "a.jsonl")
	r := save_claude(t, f, a)
	defer onb.destroy_result(&r)
	mask := gauge.configured_mask(&r.config)
	for n in 0 ..< 6 {
		fa := Fail_Alloc{backing = context.allocator, remaining = n}
		al := mem.Allocator{procedure = fail_alloc_proc, data = &fa}
		got := onb.recheck_config(r.session, &r.config, mask, al)
		if fa.failed {
			testing.expectf(t, got == .Allocation, "budget %d returned %v", n, got)
		} else {
			testing.expect_value(t, got, onb.File_Error.None)
		}
	}
}

@(test)
repeated_rechecks_do_not_grow_the_temp_allocator :: proc(t: ^testing.T) {
	f := fixture(t)
	a := make_log(t, f, "a.jsonl")
	r := save_claude(t, f, a)
	defer onb.destroy_result(&r)
	mask := gauge.configured_mask(&r.config)

	buf := make([]u8, 1 << 16)
	defer delete(buf)
	arena: mem.Arena
	mem.arena_init(&arena, buf)
	saved := context.temp_allocator
	context.temp_allocator = mem.arena_allocator(&arena)
	defer context.temp_allocator = saved
	for _ in 0 ..< 100 {
		testing.expect_value(t, onb.recheck_config(r.session, &r.config, mask, context.allocator), onb.File_Error.None)
	}
	testing.expect_value(t, arena.offset, 0)
}
