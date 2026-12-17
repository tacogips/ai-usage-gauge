#+test
#+build darwin, linux, freebsd, netbsd, openbsd
package usage_sources

import "core:fmt"
import "core:os"
import "core:sys/posix"
import "core:testing"

// I/O fault injection through the public Stop seam (plus direct unit
// tests of the private exact-read/verify helpers). Each fault must leave
// the previously published snapshot intact and permit an immediate retry
// with cold-scan parity.

@(test)
scanner_verify_region_and_short_reads :: proc(t: ^testing.T) {
	dir := test_dir(t, "verify-region")
	defer os.remove_all(dir)
	p := fmt.tprintf("%s/data.bin", dir)
	write_test_file(t, p, "0123456789ABCDEF")
	fh, oerr := os.open(p, {.Read})
	testing.expect(t, oerr == nil && fh != nil)
	defer os.close(fh)
	buf: [16]u8
	// Matching boundary region.
	ok, n, e := verify_region(fh, buf[:], 0, transmute([]u8)string("0123"))
	testing.expect(t, ok && n == 4 && e == .None)
	// Boundary mismatch is reported, not an error.
	ok, n, e = verify_region(fh, buf[:], 0, transmute([]u8)string("012X"))
	testing.expect(t, !ok && n == 4 && e == .None)
	// Discard-sample style region at the tail: match, then mismatch.
	ok, n, e = verify_region(fh, buf[:], 10, transmute([]u8)string("ABCD"))
	testing.expect(t, ok && n == 4 && e == .None)
	ok, n, e = verify_region(fh, buf[:], 10, transmute([]u8)string("ABCX"))
	testing.expect(t, !ok && n == 4 && e == .None)
	// Short positive read then EOF: only 2 of 4 expected bytes remain.
	ok, n, e = verify_region(fh, buf[:], 14, transmute([]u8)string("ABCD"))
	testing.expect(t, !ok && n == 2 && e == .UnexpectedEOF)
	// read_exact_into loops over short reads and surfaces EOF precisely.
	testing.expect(t, seek_u64(fh, 0) == .None)
	got, re := read_exact_into(fh, buf[:4])
	testing.expect(t, got == 4 && re == .None)
	testing.expect(t, seek_u64(fh, 15) == .None)
	got, re = read_exact_into(fh, buf[:4])
	testing.expect(t, got == 1 && re == .UnexpectedEOF)
}

@(private)
truncate_ctx :: struct {
	path:  string,
	calls: int,
	fired: bool,
}

@(private)
truncate_stop :: proc(ctx: rawptr) -> bool {
	c := cast(^truncate_ctx)ctx
	c.calls += 1
	if !c.fired && c.calls >= 8 {
		c.fired = true
		f, _ := os.open(c.path, {.Write, .Trunc})
		if f != nil { os.close(f) }
	}
	return false
}

@(private)
row_variant :: proc(req, msg: string) -> string {
	out := strings_replace_all(claude_row1, "\"requestId\":\"r1\"", fmt.tprintf("\"requestId\":\"%s\"", req))
	return strings_replace_all(out, "\"id\":\"m1\"", fmt.tprintf("\"id\":\"%s\"", msg))
}

@(test)
scanner_io_truncate_unexpected_eof :: proc(t: ^testing.T) {
	dir := test_dir(t, "io-eof")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	row2 := row_variant("r2", "m2")
	row3 := row_variant("r3", "m3")
	write_test_file(t, cp, cat2(claude_row1, row2))
	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	locs := []Location{{path = cp, source = .Claude}}
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	write_test_file(t, cp, row3, true)
	ctx := truncate_ctx{path = cp}
	err := refresh(&s, locs, coverage_all(), Stop{should_stop = truncate_stop, ctx = &ctx})
	testing.expect(t, ctx.fired)
	testing.expect_value(t, err, Error.UnexpectedEOF)
	v, ve := view(&s)
	testing.expect(t, ve == .None && v.generation == 1 && len(v.events) == 2)
	// Restore full content; retry succeeds with cold parity.
	write_test_file(t, cp, fmt.tprintf("%s%s%s", claude_row1, row2, row3))
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v2, _ := view(&s)
	testing.expect(t, len(v2.events) == 3)
	cold: Scanner
	testing.expect(t, init(&cold, test_limits(), context.allocator) == .None)
	defer destroy(&cold)
	testing.expect(t, refresh(&cold, locs, coverage_all(), {}) == .None)
	vc, _ := view(&cold)
	testing.expect(t, events_equal(v2.events, vc.events))
}

@(private)
replace_ctx :: struct {
	target, replacement: string,
	calls:               int,
	fired:               bool,
}

@(private)
replace_stop :: proc(ctx: rawptr) -> bool {
	c := cast(^replace_ctx)ctx
	c.calls += 1
	if !c.fired && c.calls >= 8 {
		c.fired = true
		_ = os.rename(c.replacement, c.target)
	}
	return false
}

@(test)
scanner_io_replace_changed :: proc(t: ^testing.T) {
	dir := test_dir(t, "io-changed")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	write_test_file(t, cp, claude_row1)
	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	locs := []Location{{path = cp, source = .Claude}}
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	write_test_file(t, cp, row_variant("r2", "m2"), true)
	repl := fmt.tprintf("%s/replacement.jsonl", dir)
	write_test_file(t, repl, strings_replace_all(claude_row1, "claude-x", "claude-z"))
	ctx := replace_ctx{target = cp, replacement = repl}
	err := refresh(&s, locs, coverage_all(), Stop{should_stop = replace_stop, ctx = &ctx})
	testing.expect(t, ctx.fired)
	testing.expect_value(t, err, Error.Changed)
	v, ve := view(&s)
	testing.expect(t, ve == .None && v.generation == 1 && len(v.events) == 1 && v.events[0].model == "claude-x")
	// Retry over the replacement rescans to the new content.
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v2, _ := view(&s)
	testing.expect(t, len(v2.events) == 1 && v2.events[0].model == "claude-z" && v2.reports[0].step == .Rescan)
}

@(private)
close_fd_ctx :: struct {
	device: u64,
	inode:  u128,
	calls:  int,
	closed: bool,
}

// Finds the scanner's open handle for the target file by (device, inode)
// via fstat and closes it mid-read. (/dev/fd enumeration is unavailable
// under the sandbox.)
@(private)
close_fd_stop :: proc(ctx: rawptr) -> bool {
	c := cast(^close_fd_ctx)ctx
	c.calls += 1
	if !c.closed && c.calls >= 4 {
		for fd in 3 ..< 512 {
			st: posix.stat_t
			if posix.fstat(posix.FD(fd), &st) == .OK &&
			   u64(st.st_dev) == c.device && u128(st.st_ino) == c.inode {
				posix.close(posix.FD(fd))
				c.closed = true
				break
			}
		}
	}
	return false
}

@(test)
scanner_io_close_fd_after_earlier_file :: proc(t: ^testing.T) {
	dir := test_dir(t, "io-close")
	defer os.remove_all(dir)
	ap := fmt.tprintf("%s/a.jsonl", dir)
	bp := fmt.tprintf("%s/b.jsonl", dir)
	write_test_file(t, ap, claude_row1)
	write_test_file(t, bp, claude_row1)
	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	locs := []Location{{path = ap, source = .Claude}, {path = bp, source = .Claude}}
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	// Grow only b (canonical-later); a succeeds staging first, then b's
	// open handle is closed under the scanner mid-read.
	write_test_file(t, bp, row_variant("r2", "m2"), true)
	info, serr := os.stat(bp, context.temp_allocator)
	testing.expect(t, serr == nil)
	ctx := close_fd_ctx{device = info.device, inode = info.inode}
	err := refresh(&s, locs, coverage_all(), Stop{should_stop = close_fd_stop, ctx = &ctx})
	testing.expect(t, ctx.closed)
	testing.expect_value(t, err, Error.IO)
	v, ve := view(&s)
	testing.expect(t, ve == .None && v.generation == 1 && len(v.events) == 1)
	// Retry succeeds; no leaked or corrupted staging state.
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v2, _ := view(&s)
	testing.expect(t, v2.generation == 2 && len(v2.events) == 2)
}

@(test)
scanner_growth_pending_and_sample_mismatch_rescan :: proc(t: ^testing.T) {
	dir := test_dir(t, "growth-mismatch")
	defer os.remove_all(dir)
	cp := fmt.tprintf("%s/claude.jsonl", dir)
	row2 := row_variant("r2", "m2")
	partial := row2[:30]
	write_test_file(t, cp, cat2(claude_row1, partial))
	s: Scanner
	testing.expect(t, init(&s, test_limits(), context.allocator) == .None)
	defer destroy(&s)
	locs := []Location{{path = cp, source = .Claude}}
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v, _ := view(&s)
	testing.expect(t, len(v.events) == 1 && v.reports[0].tail_state == .Pending)
	// Rewrite the pending bytes (same length, growth overall) and append
	// the rest: the poll must rescan to cold parity, never reuse stale
	// pending bytes.
	mut := transmute([]u8)partial
	mut[10] = 'b' if mut[10] != 'b' else 'c'
	write_test_file(t, cp, fmt.tprintf("%s%s%s", claude_row1, string(mut), row2[30:]), false)
	testing.expect(t, refresh(&s, locs, coverage_all(), {}) == .None)
	v2, _ := view(&s)
	testing.expect(t, v2.reports[0].step == .Rescan)
	cold: Scanner
	testing.expect(t, init(&cold, test_limits(), context.allocator) == .None)
	defer destroy(&cold)
	testing.expect(t, refresh(&cold, locs, coverage_all(), {}) == .None)
	vc, _ := view(&cold)
	testing.expect(t, events_equal(v2.events, vc.events))
	destroy(&cold)

	// Discard-sample: oversized tail across polls, then the sampled bytes
	// are rewritten before the LF arrives.
	big: [600]u8
	for i in 0..<len(big) { big[i] = 'y' }
	write_test_file(t, cp, string(big[:]), false)
	s2: Scanner
	lim := test_limits(); lim.max_line_bytes = 512
	testing.expect(t, init(&s2, lim, context.allocator) == .None)
	defer destroy(&s2)
	locs2 := []Location{{path = cp, source = .Claude, content_epoch = 7}}
	testing.expect(t, refresh(&s2, locs2, coverage_all(), {}) == .None)
	dv, _ := view(&s2)
	testing.expect(t, len(dv.events) == 0 && dv.reports[0].tail_state == .Discarding)
	big[599] = 'z'
	write_test_file(t, cp, fmt.tprintf("%s\n%s", string(big[:]), claude_row1), false)
	testing.expect(t, refresh(&s2, locs2, coverage_all(), {}) == .None)
	dv2, _ := view(&s2)
	testing.expect(t, dv2.reports[0].step == .Rescan && dv2.reports[0].counts.oversized == 1 && len(dv2.events) == 1)
	cold2: Scanner
	testing.expect(t, init(&cold2, lim, context.allocator) == .None)
	defer destroy(&cold2)
	testing.expect(t, refresh(&cold2, locs2, coverage_all(), {}) == .None)
	dvc, _ := view(&cold2)
	testing.expect(t, events_equal(dv2.events, dvc.events))
}
