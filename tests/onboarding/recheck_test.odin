package onboarding_test

// Pre-scan gate for automatic sessions: the enabled selected files and the
// approved limits file are checked again, by metadata only, before reads.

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
