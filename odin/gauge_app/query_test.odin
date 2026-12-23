#+test
package gauge_app

// Offline query oracles. Every expectation is a literal written independently
// of the encoders. Fixed UTC clock: 2024-01-01T12:01:00Z. Synthetic isolated
// fixtures only.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import S "../usage_sources"
import SW "../usage_snapshot/windows"

QT_NOW :: G1_NOON + 60

QT_C :: `{"codex":{"observedAt":"2024-01-01T00:00:00Z","windows":[{"kind":"fiveHour","usedPercent":27.5}]}}`
QT_MARKER :: "SECRET-MARKER-7f3a"

Qt_Out :: struct {
	code: int,
	diag: string,
	text: string,
}

Qt_Fix :: struct {
	dir, state, a, b, c: string,
}

@(private)
qt_fix :: proc(t: ^testing.T, name: string) -> Qt_Fix {
	dir := g1_dir(t, fmt.tprintf("query-%s", name))
	f := Qt_Fix{dir = dir, state = fmt.tprintf("%s/state", dir), a = fmt.tprintf("%s/a.jsonl", dir), b = fmt.tprintf("%s/b.jsonl", dir), c = fmt.tprintf("%s/c.json", dir)}
	testing.expect(t, os.make_directory_all(f.state) == nil)
	good := fmt.tprintf("%s%s", codex_head(), codex_line(80_000))
	g1_write(t, f.a, good)
	g1_write(t, f.b, strings.concatenate({
		`{"timestamp":"2024-01-01T11:00:00Z","type":"session_meta","payload":{"id":"cs1"}}`, "\n",
		`{"timestamp":"2024-01-01T11:01:00Z","type":"turn_context","payload":{"model":"unknown-model-x"}}`, "\n",
		codex_line(80_000),
	}, context.temp_allocator))
	g1_write(t, f.c, QT_C)
	return f
}

@(private)
qt_run :: proc(t: ^testing.T, args: []string, allocator := context.allocator, now := i64(QT_NOW), stop := S.Stop{}) -> Qt_Out {
	req, err := parse_query(args, context.allocator)
	if !testing.expect_value(t, err, Config_Error.None) { return {code = -1} }
	defer destroy_config(&req.cfg)
	res := query_run(&req, allocator, Query_Env{fixed_now = true, now_secs = now, stop = stop})
	text := strings.clone(string(res.out.b[:res.out.n]), context.temp_allocator)
	// No input-derived text, path or marker may ever reach the output.
	testing.expect(t, !strings.contains(text, QT_MARKER))
	testing.expect(t, !strings.contains(text, "/"))
	testing.expect(t, !strings.contains(text, "cs1"))
	testing.expect(t, text == "" || strings.has_suffix(text, "\n"))
	return {code = res.code, diag = res.diag, text = text}
}

@(private)
qt_expect :: proc(t: ^testing.T, args: []string, code: int, text: string, loc := #caller_location) {
	got := qt_run(t, args)
	testing.expect_value(t, got.code, code, loc)
	testing.expect_value(t, got.diag, "", loc)
	testing.expect_value(t, got.text, text, loc)
}

@(test)
query_grammar :: proc(t: ^testing.T) {
	f := qt_fix(t, "grammar")
	defer os.remove_all(f.dir)
	ok := [][]string{
		{"config-check", "--state-dir", f.state, "--codex", f.a},
		{"usage-snapshot", "--json", "--state-dir", f.state, "--codex", f.a},
		{"usage-snapshot", "--state-dir", f.state, "--codex", f.a, "--rate-limits", f.c},
		{"rate-limits", "--json", "--codex", f.a, "--state-dir", f.state, "--rate-limits", f.c},
	}
	for args in ok {
		req, err := parse_query(args, context.allocator)
		testing.expect_value(t, err, Config_Error.None)
		if err == .None { destroy_config(&req.cfg) }
	}
	bad := [][]string{
		{},
		{"--json"},
		{"config-check", "--json", "--state-dir", f.state, "--codex", f.a}, // no json for config
		{"usage-snapshot", "--state-dir", f.state, "--json", "--codex", f.a}, // json must follow the verb
		{"usage-snapshot", "--json", "--json", "--state-dir", f.state, "--codex", f.a},
		{"usage-snapshot", "--state-dir", f.state, "--codex", f.a, "--ui", "dashboard"},
		{"usage-snapshot", "--state-dir", f.state, "--codex", f.a, "--budget", "10"},
		{"usage-snapshot", "--state-dir", f.state, "--codex", f.a, "--refresh", "5"},
		{"usage-snapshot", "--codex", f.a}, // explicit state path required
		{"usage-snapshot", "--state-dir", f.state}, // explicit input required
		{"usage-snapshot", "--state-dir", f.state, "--state-dir", f.state, "--codex", f.a},
		{"usage-snapshot", "--state-dir", f.state, "--codex", f.a, "--codex", f.a},
		{"rate-limits", "--state-dir", f.state, "--codex", f.a, "--rate-limits", f.a}, // alias of a source
		{"rate-limits", "--state-dir", f.state, "--codex", f.a, "--rate-limits", "relative.json"},
		{"rate-limits", "--state-dir", f.state, "--codex", f.a, "--rate-limits", f.c, "--rate-limits", f.c},
		{"usage-snapshot", "--state-dir", f.state, "--codex"},
		{"unknown", "--state-dir", f.state, "--codex", f.a},
	}
	for args in bad {
		req, err := parse_query(args, context.allocator)
		testing.expect(t, err != .None)
		if err == .None { destroy_config(&req.cfg) }
	}
	// A verb used as a flag value is a value, never a verb.
	testing.expect_value(t, len(QUERY_PROVIDER_NAMES), 5)
	_, isverb := query_verb_of([]string{"--state-dir", "config-check"})
	testing.expect(t, !isverb)
}

@(test)
query_process_literals :: proc(t: ^testing.T) {
	f := qt_fix(t, "literals")
	defer os.remove_all(f.dir)
	st, a, b, c := f.state, f.a, f.b, f.c
	qt_expect(t, {"config-check", "--state-dir", st, "--codex", a}, 0, "config ok\n")
	qt_expect(t, {"usage-snapshot", "--state-dir", st, "--codex", a}, 0, "ok days=30 tokens=80000 usd=0.1\n")
	qt_expect(t, {"usage-snapshot", "--json", "--state-dir", st, "--codex", a}, 0, "{\"status\":\"ok\",\"days\":30,\"tokens\":80000,\"usd\":\"0.1\"}\n")
	qt_expect(t, {"rate-limits", "--state-dir", st, "--codex", a, "--rate-limits", c}, 0, "ok codex.fiveHour=72.5% stale\n")
	qt_expect(t, {"rate-limits", "--json", "--state-dir", st, "--codex", a, "--rate-limits", c}, 0,
		"{\"status\":\"ok\",\"windows\":[{\"provider\":\"codex\",\"kind\":\"fiveHour\",\"remaining\":72.5,\"stale\":true}]}\n")
	// Unpriced usage withholds totals of every kind but keeps valid quota.
	qt_expect(t, {"usage-snapshot", "--state-dir", st, "--codex", b, "--rate-limits", c}, 1, "partial malformed=0 unpriced=1 codex.fiveHour=72.5% stale\n")
	qt_expect(t, {"rate-limits", "--state-dir", st, "--codex", b, "--rate-limits", c}, 1, "partial malformed=0 unpriced=1 codex.fiveHour=72.5% stale\n")
	qt_expect(t, {"usage-snapshot", "--json", "--state-dir", st, "--codex", b, "--rate-limits", c}, 1,
		"{\"status\":\"partial\",\"malformed\":0,\"unpriced\":1,\"windows\":[{\"provider\":\"codex\",\"kind\":\"fiveHour\",\"remaining\":72.5,\"stale\":true}]}\n")
	qt_expect(t, {"rate-limits", "--json", "--state-dir", st, "--codex", b, "--rate-limits", c}, 1,
		"{\"status\":\"partial\",\"malformed\":0,\"unpriced\":1,\"windows\":[{\"provider\":\"codex\",\"kind\":\"fiveHour\",\"remaining\":72.5,\"stale\":true}]}\n")
	// Malformed explicit document: independent usage evidence only.
	g1_write(t, c, "[")
	qt_expect(t, {"usage-snapshot", "--state-dir", st, "--codex", a, "--rate-limits", c}, 1, "partial malformed=0 unpriced=0\n")
	qt_expect(t, {"rate-limits", "--json", "--state-dir", st, "--codex", a, "--rate-limits", c}, 1, "{\"status\":\"partial\",\"malformed\":0,\"unpriced\":0}\n")
	// A limits file that is not named is never read, even in the state directory.
	g1_write(t, fmt.tprintf("%s/rate-limits.json", st), QT_C)
	qt_expect(t, {"rate-limits", "--state-dir", st, "--codex", a}, 1, "partial malformed=0 unpriced=0\n")
	qt_expect(t, {"usage-snapshot", "--state-dir", st, "--codex", a}, 0, "ok days=30 tokens=80000 usd=0.1\n")
}

@(private)
qt_limits :: proc(t: ^testing.T, f: Qt_Fix, doc: string, code: int, text: string, loc := #caller_location) {
	g1_write(t, f.c, doc)
	qt_expect(t, {"rate-limits", "--state-dir", f.state, "--codex", f.a, "--rate-limits", f.c}, code, text, loc)
}

@(test)
query_quota_documents :: proc(t: ^testing.T) {
	f := qt_fix(t, "quota-docs")
	defer os.remove_all(f.dir)
	partial :: "partial malformed=0 unpriced=0\n"
	// Zero and exhaustion boundaries; percentages round-trip shortest.
	qt_limits(t, f, `{"codex":{"observedAt":"2024-01-01T12:00:30Z","windows":[{"kind":"weekly","usedPercent":100},{"kind":"fiveHour","remainingPercent":100}]}}`, 0,
		"ok codex.fiveHour=100% fresh codex.weekly=0% fresh\n")
	qt_limits(t, f, `{"codex":{"observedAt":"2024-01-01T12:00:30Z","windows":[{"kind":"weekly","usedPercent":0,"remainingPercent":100}]}}`, 0, "ok codex.weekly=100% fresh\n")
	// Provider order claude, codex, gemini, kiro, muse; windows fiveHour then weekly.
	qt_limits(t, f, `{"muse":{"observedAt":"2024-01-01T12:00:30Z","windows":[{"kind":"weekly","usedPercent":1}]},"claude":{"observedAt":"2024-01-01T12:00:30Z","windows":[{"kind":"weekly","usedPercent":2},{"kind":"fiveHour","usedPercent":3.25}]}}`, 0,
		"ok claude.fiveHour=96.75% fresh claude.weekly=98% fresh muse.weekly=99% fresh\n")
	// Staleness after 300 seconds or at reset.
	qt_limits(t, f, `{"codex":{"observedAt":"2024-01-01T11:56:00Z","windows":[{"kind":"weekly","usedPercent":50}]}}`, 0, "ok codex.weekly=50% fresh\n")
	qt_limits(t, f, `{"codex":{"observedAt":"2024-01-01T11:55:59Z","windows":[{"kind":"weekly","usedPercent":50}]}}`, 0, "ok codex.weekly=50% stale\n")
	qt_limits(t, f, `{"codex":{"observedAt":"2024-01-01T12:00:30Z","windows":[{"kind":"weekly","usedPercent":50,"resetsAt":"2024-01-01T12:01:00Z"}]}}`, 0, "ok codex.weekly=50% stale\n")
	qt_limits(t, f, `{"codex":{"observedAt":"2024-01-01T12:00:30Z","windows":[{"kind":"weekly","usedPercent":50,"resetsAt":"2024-01-01T12:01:01Z"}]}}`, 0, "ok codex.weekly=50% fresh\n")
	// Future tolerance is 60 seconds.
	qt_limits(t, f, `{"codex":{"observedAt":"2024-01-01T12:02:00Z","windows":[{"kind":"weekly","usedPercent":50}]}}`, 0, "ok codex.weekly=50% fresh\n")
	qt_limits(t, f, `{"codex":{"observedAt":"2024-01-01T12:02:01Z","windows":[{"kind":"weekly","usedPercent":50}]}}`, 1, partial)
	// Each malformed document is discarded whole, never repaired.
	bad := []string{
		``, `{`, `[]`, `null`, `{"codex":[]}`, `{"codex":{}}`,
		`{"codex":{"observedAt":"yesterday","windows":[]}}`,
		`{"codex":{"observedAt":"2024-01-01T00:00:00Z","windows":{}}}`,
		`{"codex":{"observedAt":"2024-01-01T00:00:00Z","windows":[1]}}`,
		`{"codex":{"observedAt":"2024-01-01T00:00:00Z","windows":[{"kind":"monthly","usedPercent":1}]}}`,
		`{"codex":{"observedAt":"2024-01-01T00:00:00Z","windows":[{"kind":"weekly"}]}}`,
		`{"codex":{"observedAt":"2024-01-01T00:00:00Z","windows":[{"kind":"weekly","usedPercent":101}]}}`,
		`{"codex":{"observedAt":"2024-01-01T00:00:00Z","windows":[{"kind":"weekly","usedPercent":-1}]}}`,
		`{"codex":{"observedAt":"2024-01-01T00:00:00Z","windows":[{"kind":"weekly","usedPercent":"5"}]}}`,
		`{"codex":{"observedAt":"2024-01-01T00:00:00Z","windows":[{"kind":"weekly","usedPercent":1e999}]}}`,
		`{"codex":{"observedAt":"2024-01-01T00:00:00Z","windows":[{"kind":"weekly","usedPercent":30,"remainingPercent":30}]}}`,
		`{"codex":{"observedAt":"2024-01-01T00:00:00Z","windows":[{"kind":"weekly","usedPercent":1},{"kind":"weekly","usedPercent":2}]}}`,
		`{"codex":{"observedAt":"2024-01-01T00:00:00Z","windows":[{"kind":"weekly","usedPercent":1,"resetsAt":"soon"}]}}`,
		`{"claude":{"observedAt":"2024-01-01T00:00:00Z","windows":[{"kind":"weekly","usedPercent":1}]},"codex":{"observedAt":"x"}}`,
	}
	for doc in bad { qt_limits(t, f, doc, 1, partial) }
	// Missing explicit document and a directory in its place are not data.
	os.remove(f.c)
	qt_expect(t, {"rate-limits", "--state-dir", f.state, "--codex", f.a, "--rate-limits", f.c}, 1, partial)
	// An oversized document is rejected before it is read.
	big, _ := strings.repeat(" ", QUERY_LIMITS_MAX + 1, context.temp_allocator)
	qt_limits(t, f, fmt.tprintf("%s%s", QT_C, big), 1, partial)
}

@(test)
query_log_quota :: proc(t: ^testing.T) {
	f := qt_fix(t, "log-quota")
	defer os.remove_all(f.dir)
	rec :: `{"timestamp":"2024-01-01T12:00:01Z","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"primary":{"window_minutes":10080,"used_percent":27.5},"secondary":{"window_minutes":300,"used_percent":100,"resets_in_seconds":90}}}}` + "\n"
	g1_write(t, f.a, fmt.tprintf("%s%s%s", codex_head(), codex_line(80_000), rec))
	// Log-only quota with null info and independent pricing.
	qt_expect(t, {"rate-limits", "--state-dir", f.state, "--codex", f.a}, 0, "ok codex.fiveHour=0% fresh codex.weekly=72.5% fresh\n")
	qt_expect(t, {"usage-snapshot", "--state-dir", f.state, "--codex", f.a}, 0, "ok days=30 tokens=80000 usd=0.1\n")
	// A newer log observation replaces the whole older cache observation.
	// The document is a literal, never a format string: braces stay as written.
	older :: `{"codex":{"observedAt":"2024-01-01T12:00:00Z","windows":[{"kind":"fiveHour","usedPercent":10},{"kind":"weekly","usedPercent":20}]}}`
	g1_write(t, f.c, older)
	qt_expect(t, {"rate-limits", "--state-dir", f.state, "--codex", f.a, "--rate-limits", f.c}, 0, "ok codex.fiveHour=0% fresh codex.weekly=72.5% fresh\n")
	// A superseded stale cache does not pass its stale mark to the log windows.
	g1_write(t, f.c, `{"codex":{"observedAt":"2024-01-01T11:00:00Z","windows":[{"kind":"weekly","usedPercent":20,"resetsAt":"2024-01-01T11:30:00Z"}]}}`)
	qt_expect(t, {"rate-limits", "--state-dir", f.state, "--codex", f.a, "--rate-limits", f.c}, 0, "ok codex.fiveHour=0% fresh codex.weekly=72.5% fresh\n")
	// Superseded is not invalid: the same older document with one bad window is
	// reported partial although the log still wins.
	g1_write(t, f.c, `{"codex":{"observedAt":"2024-01-01T12:00:00Z","windows":[{"kind":"fiveHour","usedPercent":101}]}}`)
	qt_expect(t, {"rate-limits", "--state-dir", f.state, "--codex", f.a, "--rate-limits", f.c}, 1,
		"partial malformed=0 unpriced=0 codex.fiveHour=0% fresh codex.weekly=72.5% fresh\n")
	// A tie keeps the cache.
	g1_write(t, f.c, `{"codex":{"observedAt":"2024-01-01T12:00:01Z","windows":[{"kind":"fiveHour","usedPercent":10}]}}`)
	qt_expect(t, {"rate-limits", "--state-dir", f.state, "--codex", f.a, "--rate-limits", f.c}, 0, "ok codex.fiveHour=90% fresh\n")
	// An invalid cache is dropped without hiding a valid log observation.
	g1_write(t, f.c, `[`)
	qt_expect(t, {"rate-limits", "--state-dir", f.state, "--codex", f.a, "--rate-limits", f.c}, 1,
		"partial malformed=0 unpriced=0 codex.fiveHour=0% fresh codex.weekly=72.5% fresh\n")
	// Unpriced usage leaves the log windows reportable.
	g1_write(t, f.b, fmt.tprintf("%s%s%s%s",
		`{"timestamp":"2024-01-01T11:00:00Z","type":"session_meta","payload":{"id":"cs1"}}`+"\n",
		`{"timestamp":"2024-01-01T11:01:00Z","type":"turn_context","payload":{"model":"unknown-model-x"}}`+"\n",
		codex_line(80_000), rec))
	qt_expect(t, {"rate-limits", "--state-dir", f.state, "--codex", f.b}, 1, "partial malformed=0 unpriced=1 codex.fiveHour=0% fresh codex.weekly=72.5% fresh\n")
}

@(test)
query_malformed_and_missing :: proc(t: ^testing.T) {
	f := qt_fix(t, "malformed")
	defer os.remove_all(f.dir)
	// Malformed and truncated usage never yield totals; no content leaks.
	g1_write(t, f.a, fmt.tprintf("%s%s", codex_head(), codex_line(80_000)))
	g1_write(t, f.a, fmt.tprintf("not json %s\n", QT_MARKER), true)
	got := qt_run(t, {"usage-snapshot", "--state-dir", f.state, "--codex", f.a})
	testing.expect_value(t, got.code, 1)
	testing.expect(t, strings.has_prefix(got.text, "partial malformed="))
	testing.expect(t, !strings.contains(got.text, "tokens="))
	testing.expect(t, !strings.contains(got.text, "usd="))
	g1_write(t, f.a, fmt.tprintf("%s%s", codex_head(), codex_line(80_000)))
	g1_write(t, f.a, `{"timestamp":"2024-01-01T12:00:02Z","type":"event_msg","payload":{"type":"token_count"`, true)
	got = qt_run(t, {"usage-snapshot", "--json", "--state-dir", f.state, "--codex", f.a})
	testing.expect_value(t, got.code, 1)
	testing.expect(t, strings.has_prefix(got.text, `{"status":"partial"`))
	testing.expect(t, !strings.contains(got.text, "tokens"))
	// A missing source is a runtime failure with empty output.
	for verb in ([]string{"config-check", "usage-snapshot", "rate-limits"}) {
		miss := fmt.tprintf("%s/missing.jsonl", f.dir)
		got = qt_run(t, {verb, "--state-dir", f.state, "--codex", miss})
		testing.expect_value(t, got.code, 1)
		testing.expect_value(t, got.diag, "unavailable")
		testing.expect_value(t, got.text, "")
	}
}

@(private)
qt_always_stop :: proc(ctx: rawptr) -> bool { return true }

@(private)
Qt_Countdown :: struct { left: int }

@(private)
qt_countdown_stop :: proc(ctx: rawptr) -> bool {
	c := (^Qt_Countdown)(ctx)
	if c.left <= 0 { return true }
	c.left -= 1
	return false
}

@(test)
query_interruption :: proc(t: ^testing.T) {
	f := qt_fix(t, "interrupt")
	defer os.remove_all(f.dir)
	args := []string{"usage-snapshot", "--state-dir", f.state, "--codex", f.a, "--rate-limits", f.c}
	// Stopping at every poll point before publication yields no output.
	saw_literal := false
	for n in 0 ..< 400 {
		cd := Qt_Countdown{left = n}
		got := qt_run(t, args, stop = S.Stop{should_stop = qt_countdown_stop, ctx = &cd})
		if got.text == "" {
			testing.expect_value(t, got.code, 1)
			testing.expect_value(t, got.diag, "unavailable")
		} else {
			testing.expect_value(t, got.text, "ok days=30 tokens=80000 usd=0.1\n")
			saw_literal = true
		}
	}
	testing.expect(t, saw_literal)
	got := qt_run(t, args, stop = S.Stop{should_stop = qt_always_stop})
	testing.expect_value(t, got.code, 1)
	testing.expect_value(t, got.text, "")
}

@(test)
query_allocation_failure :: proc(t: ^testing.T) {
	f := qt_fix(t, "alloc")
	defer os.remove_all(f.dir)
	args := []string{"rate-limits", "--state-dir", f.state, "--codex", f.a, "--rate-limits", f.c}
	want := "ok codex.fiveHour=72.5% stale\n"
	saw_ok, saw_fail := false, false
	extra := 0
	for budget in 0 ..< 20000 {
		if saw_ok { extra += 1 }
		if extra > 3 { break }
		st := Fail_State{budget = budget, backing = context.allocator}
		a := mem.Allocator{procedure = fail_alloc, data = &st}
		got := qt_run(t, args, a)
		if got.text == "" {
			// Hard failure: nothing published, fixed diagnostic only.
			testing.expect_value(t, got.code, 1)
			testing.expect_value(t, got.diag, "unavailable")
			saw_fail = true
		} else {
			// Memory pressure may never turn into a different document.
			testing.expect_value(t, got.text, want)
			saw_ok = true
		}
	}
	testing.expect(t, saw_ok && saw_fail)
}

@(test)
query_release_predicate :: proc(t: ^testing.T) {
	good := Query_Evidence{scanned = true, viewed = true, has_totals = true, exact = true, active_has_cost = true, sel_has_cost = true, sel_tokens = 5, active_events = 1}
	testing.expect(t, query_release(&good, true))
	testing.expect(t, !query_release(&good, false))
	m := good; m.scanned = false;   testing.expect(t, !query_release(&m, true))
	m = good;  m.viewed = false;    testing.expect(t, !query_release(&m, true))
	m = good;  m.has_totals = false; testing.expect(t, !query_release(&m, true))
	m = good;  m.exact = false;     testing.expect(t, !query_release(&m, true))
	m = good;  m.unpriced = 1;      testing.expect(t, !query_release(&m, true))
	m = good;  m.active_has_cost = false; testing.expect(t, !query_release(&m, true))
	m = good;  m.sel_has_cost = false; testing.expect(t, !query_release(&m, true))
	// An exact empty interval has zero totals.
	empty := Query_Evidence{scanned = true, viewed = true, has_totals = true, exact = true}
	testing.expect(t, query_release(&empty, true))
	snap := query_decide(.Usage, &empty, true, false, true, {})
	out: Out_Buf
	testing.expect(t, render_query(&snap, false, &out))
	testing.expect_value(t, string(out.b[:out.n]), "ok days=30 tokens=0 usd=0\n")
	// Totals and counts: overlapping intervals take max, never a sum (worker),
	// and a partial result carries no totals even when released data exists.
	part := query_decide(.Usage, &good, true, true, false, {})
	testing.expect(t, part.status == .Partial && !part.has_totals && part.has_counts)
	nowin := query_decide(.Limits, &good, true, false, true, {})
	testing.expect(t, nowin.status == .Partial)
}

@(test)
query_usd_text :: proc(t: ^testing.T) {
	cases := []struct { mag: u128, scale: u8, want: string }{
		{0, 0, "0"}, {0, 12, "0"}, {1, 1, "0.1"}, {100, 2, "1"}, {125, 2, "1.25"},
		{1_250_000_000_000, 12, "1.25"}, {5, 12, "0.000000000005"}, {123456, 0, "123456"},
		{1_000_000_000_000, 12, "1"},
	}
	for c in cases {
		buf: [48]u8
		n, ok := format_usd(SW.Decimal{mag = c.mag, scale = c.scale}, buf[:])
		testing.expect(t, ok)
		testing.expect_value(t, string(buf[:n]), c.want)
	}
	buf: [48]u8
	_, ok := format_usd(SW.Decimal{mag = 1, scale = 0, neg = true}, buf[:])
	testing.expect(t, !ok)
}

@(test)
query_decode_direct :: proc(t: ^testing.T) {
	q: Query_Quota
	at := i64(0)
	// Unknown root and provider keys are ignored; a provider without windows
	// stays absent; the document remains valid.
	doc := `{"extra":1,"gemini":{"observedAt":"2024-01-01T12:00:30Z","note":"x"},"codex":{"observedAt":"2024-01-01T12:00:30Z","windows":[{"kind":"weekly","usedPercent":100,"extra":true}]}}`
	testing.expect(t, decode_query_limits(transmute([]u8)doc, QT_NOW, &q, &at, context.allocator))
	testing.expect(t, !q[2][0].present && !q[2][1].present)
	testing.expect(t, q[1][1].present && q[1][1].remaining == 0)
	// Exhaustion is positive zero, never "-0".
	testing.expect(t, !(1 / q[1][1].remaining < 0))
	testing.expect(t, at != 0)
	// A malformed document leaves no partial output behind.
	bad := `{"codex":{"observedAt":"2024-01-01T12:00:30Z","windows":[{"kind":"weekly","usedPercent":5},{"kind":"bogus"}]}}`
	testing.expect(t, !decode_query_limits(transmute([]u8)bad, QT_NOW, &q, &at, context.allocator))
	testing.expect(t, !query_any_window(&q))
}
