#+test
package tray_host

import "core:testing"
import "core:fmt"
import si "gekko:status_item"
import tm "../tray_model"
import uw "../usage_windows"
import p "portable"

// Scenarios run in separate
// fresh processes with ODIN_TEST_INLINE=true and -tests:tray_host.<name>
// so that they execute on the process main thread. `worker_rejection` runs on a
// worker thread without inlining.

fixture :: proc(dashboard_open: bool) -> tm.Input {
	return tm.Input {
		sample = tm.Sample{present = true, spend = uw.Decimal{mag = 25, scale = 1}},
		budget = tm.OptDecimal{present = true, value = uw.Decimal{mag = 10}},
		cycle = uw.Cycle{kind = .Daily},
		pie_mask = tm.BUDGET_BIT,
		ratio_mask = tm.BUDGET_BIT,
		menu_mask = tm.CHART_ELIGIBLE_MASK &~ tm.BUDGET_BIT,
		show_cost = true,
		default_refresh = 60,
		now = uw.Instant{secs = 2_000},
		dashboard_open = dashboard_open,
	}
}

@(test)
worker_rejection :: proc(t: ^testing.T) {
	h := new(Host)
	defer free(h)
	rep := init(h, 1)
	testing.expect_value(t, rep.outcome, Outcome.Wrong_Thread)
	testing.expect(t, !rep.snapshot_valid)
}

@(test)
guards_on_main :: proc(t: ^testing.T) {
	testing.expect_value(t, init(nil, 1).outcome, Outcome.Nil_Host)
	h := new(Host)
	defer free(h)
	// Zero storage: only init and invalidate are accepted.
	testing.expect_value(t, update(h, nil).outcome, Outcome.Uninitialized)
	testing.expect_value(t, attach(h).outcome, Outcome.Uninitialized)
	r := invalidate(h)
	testing.expect(t, r.outcome == .Ok && r.cleanup_complete && r.phase == .Zero)
	// Instance zero reaches the model and keeps storage zero.
	r = init(h, 0)
	testing.expect_value(t, r.outcome, Outcome.Model_Error)
	testing.expect_value(t, r.stage, Stage.Init)
	testing.expect_value(t, r.tm_error, tm.Error.InvalidInstance)
	testing.expect_value(t, init(h, 3).outcome, Outcome.Ok)
	testing.expect_value(t, init(h, 3).outcome, Outcome.Already_Initialized)
	testing.expect_value(t, attach(h).outcome, Outcome.Unpublished)
	testing.expect_value(t, update(h, nil).outcome, Outcome.Nil_Input)
	r = invalidate(h)
	testing.expect(t, r.outcome == .Ok && r.cleanup_complete && r.phase == .Zero)
	testing.expect_value(t, update(h, nil).outcome, Outcome.Uninitialized)
}

// B-21: set_defer_display uses the full enter() guard. Before init it is a
// clean no-op that neither dirties the storage nor poisons a later init.
@(test)
set_defer_display_guards :: proc(t: ^testing.T) {
	set_defer_display(nil, true) // nil host: refused, no crash
	h := new(Host)
	defer free(h)
	set_defer_display(h, true) // zero storage: Uninitialized, nothing mutated
	for b in h.storage {
		testing.expect_value(t, b, u8(0))
	}
	testing.expect_value(t, init(h, 1).outcome, Outcome.Ok)
	set_defer_display(h, true)
	inp := fixture(false)
	testing.expect_value(t, update(h, &inp).outcome, Outcome.Ok)
	// Dirty storage with a clear marker stays refused and untouched.
	h2 := new(Host)
	defer free(h2)
	h2.storage[len(h2.storage) - 1] = 1
	set_defer_display(h2, true)
	testing.expect_value(t, h2.storage[len(h2.storage) - 1], u8(1))
	testing.expect_value(t, invalidate(h).outcome, Outcome.Ok)
}

@(test)
dirty_storage :: proc(t: ^testing.T) {
	h := new(Host)
	defer free(h)
	h.storage[len(h.storage) - 1] = 1
	testing.expect_value(t, init(h, 1).outcome, Outcome.Dirty)
	// Marker clear but storage dirty: every operation refuses, none trusts it,
	// and invalidate never reports a clean zero.
	r := invalidate(h)
	testing.expect_value(t, r.outcome, Outcome.Dirty)
	testing.expect(t, !r.snapshot_valid && !r.cleanup_complete)
	testing.expect_value(t, update(h, nil).outcome, Outcome.Dirty)
	testing.expect_value(t, attach(h).outcome, Outcome.Dirty)
	testing.expect_value(t, h.storage[len(h.storage) - 1], u8(1))
}

// Guard refusals on a valid host carry a real snapshot.
@(test)
valid_host_refusals_snapshot :: proc(t: ^testing.T) {
	h := new(Host)
	defer free(h)
	testing.expect_value(t, init(h, 1).outcome, Outcome.Ok)
	r := init(h, 1)
	testing.expect_value(t, r.outcome, Outcome.Already_Initialized)
	testing.expect(t, r.snapshot_valid && r.phase == .Detached)
	testing.expect_value(t, invalidate(h).outcome, Outcome.Ok)
	r = attach(h)
	testing.expect_value(t, r.outcome, Outcome.Uninitialized)
	testing.expect(t, r.snapshot_valid && r.phase == .Zero)
}

@(test)
detached_update_stores_desired_only :: proc(t: ^testing.T) {
	h := new(Host)
	defer free(h)
	testing.expect_value(t, init(h, 1).outcome, Outcome.Ok)
	inp := fixture(false)
	r := update(h, &inp)
	testing.expect_value(t, r.outcome, Outcome.Ok)
	testing.expect(t, r.model_accepted && r.has_desired && !r.has_installed)
	testing.expect(t, !r.si_attempted && !r.publication_attempted)
	testing.expect_value(t, r.phase, Phase.Detached)
	// Equal input: no native work.
	r = update(h, &inp)
	testing.expect(t, r.outcome == .Ok && !r.si_attempted)
	testing.expect_value(t, poll_one(h).outcome, Outcome.Not_Attached)
	testing.expect_value(t, resync(h).outcome, Outcome.Not_Attached)
	testing.expect_value(t, detach(h).outcome, Outcome.Ok)
	testing.expect_value(t, invalidate(h).outcome, Outcome.Ok)
}

// Without an application the facade refuses attach: the host stays detached
// and the error is surfaced with the exact native result.
@(test)
attach_without_application_fails :: proc(t: ^testing.T) {
	h := new(Host)
	defer free(h)
	testing.expect_value(t, init(h, 1).outcome, Outcome.Ok)
	inp := fixture(false)
	testing.expect_value(t, update(h, &inp).outcome, Outcome.Ok)
	r := attach(h)
	testing.expect_value(t, r.outcome, Outcome.Native_Error)
	testing.expect_value(t, r.stage, Stage.Attach)
	testing.expect(t, r.si_attempted && r.publication_attempted && !r.publication_committed)
	testing.expect_value(t, r.si_result, si.Result.Missing_App)
	testing.expect_value(t, r.phase, Phase.Detached)
	testing.expect_value(t, invalidate(h).outcome, Outcome.Ok)
}

@(test)
forced_attach_refusal_and_recovery :: proc(t: ^testing.T) {
	Counter :: struct {
		calls: int,
	}
	cnt: Counter
	before_call = proc(call: Call, data: rawptr) -> si.Result {
		(^Counter)(data).calls += 1
		return .Capacity if call == .Attach else .Ok
	}
	before_data = &cnt
	defer {
		before_call = nil
		before_data = nil
	}
	h := new(Host)
	defer free(h)
	testing.expect_value(t, init(h, 1).outcome, Outcome.Ok)
	inp := fixture(false)
	testing.expect_value(t, update(h, &inp).outcome, Outcome.Ok)
	r := attach(h)
	testing.expect_value(t, r.outcome, Outcome.Native_Error)
	testing.expect_value(t, r.si_result, si.Result.Capacity)
	testing.expect_value(t, cnt.calls, 1)
	testing.expect_value(t, r.phase, Phase.Detached)
	testing.expect(t, !r.publication_committed && !r.has_installed && r.has_desired)
	// Recovery: the same desired state is retried once the refusal is lifted.
	// Without an application the real facade refuses with Missing_App, and the
	// host is still detached with its desired token intact.
	before_call = nil
	r = attach(h)
	testing.expect_value(t, r.outcome, Outcome.Native_Error)
	testing.expect_value(t, r.si_result, si.Result.Missing_App)
	testing.expect_value(t, r.phase, Phase.Detached)
	testing.expect_value(t, cnt.calls, 1)
	testing.expect_value(t, invalidate(h).outcome, Outcome.Ok)
}

// Rollback: real si.attach succeeds, then p.commit_attach fails because the
// model generation moved. The host must detach the fresh native handle, so
// repeating past si.MAX_SLOTS never reaches Capacity.
@(test)
commit_attach_failure_detaches_handle :: proc(t: ^testing.T) {
	app_res := si.begin_accessory()
	testing.expect(t, app_res == .Ok || app_res == .Existing_App)
	h := new(Host)
	defer free(h)
	testing.expect_value(t, init(h, 1).outcome, Outcome.Ok)
	inp := fixture(false)
	testing.expect_value(t, update(h, &inp).outcome, Outcome.Ok)
	before_call = proc(call: Call, data: rawptr) -> si.Result {
		if call == .Attach {
			impl((^Host)(data)).core.prepared.generation += 1
		}
		return .Ok
	}
	before_data = h
	defer {
		before_call = nil
		before_data = nil
	}
	for _ in 0 ..< si.MAX_SLOTS + 1 {
		r := attach(h)
		testing.expect_value(t, r.outcome, Outcome.Invalid_View)
		testing.expect_value(t, r.stage, Stage.Attach)
		testing.expect_value(t, r.si_result, si.Result.Ok)
		testing.expect_value(t, r.phase, Phase.Detached)
		testing.expect(t, !r.has_installed && !r.publication_committed)
	}
	before_call = nil
	before_data = nil
	r := attach(h)
	testing.expect_value(t, r.outcome, Outcome.Ok)
	testing.expect(t, r.publication_committed)
	testing.expect_value(t, detach(h).outcome, Outcome.Ok)
	ri := invalidate(h)
	testing.expect(t, ri.outcome == .Ok && ri.cleanup_complete)
}

// fixture_perform_id must work on the initial post-attach revision
// (installed.revision == installed.lifetime) with no intervening update.
@(test)
fixture_perform_id_initial_revision :: proc(t: ^testing.T) {
	app_res := si.begin_accessory()
	testing.expect(t, app_res == .Ok || app_res == .Existing_App)
	h := new(Host)
	defer free(h)
	testing.expect_value(t, init(h, 1).outcome, Outcome.Ok)
	inp := fixture(false)
	testing.expect_value(t, update(h, &inp).outcome, Outcome.Ok)
	ra := attach(h)
	testing.expect_value(t, ra.outcome, Outcome.Ok)
	testing.expect(t, ra.publication_committed)
	testing.expect(t, ra.installed.lifetime != 0)
	testing.expect_value(t, ra.installed.revision, ra.installed.lifetime)
	id := fixture_published_id("Refresh")
	testing.expect(t, id != 0)
	testing.expect(t, fixture_perform_id(h, id))
	pr := poll_one(h)
	testing.expect_value(t, pr.outcome, Outcome.Ok)
	testing.expect(t, pr.event_consumed && pr.model_accepted)
	testing.expect_value(t, pr.intent.kind, tm.Intent_Kind.Refresh)
	testing.expect_value(t, detach(h).outcome, Outcome.Ok)
	ri := invalidate(h)
	testing.expect(t, ri.outcome == .Ok && ri.cleanup_complete)
}

@(test)
reentry_is_busy :: proc(t: ^testing.T) {
	// The attach seam reenters the host once; the nested call must see Busy.
	State :: struct {
		h:      ^Host,
		nested: Outcome,
	}
	st: State
	h := new(Host)
	defer free(h)
	st.h = h
	before_call = proc(call: Call, data: rawptr) -> si.Result {
		s := (^State)(data)
		if call == .Attach {
			s.nested = detach(s.h).outcome
		}
		return .Capacity
	}
	before_data = &st
	defer {
		before_call = nil
		before_data = nil
	}
	testing.expect_value(t, init(h, 1).outcome, Outcome.Ok)
	inp := fixture(false)
	testing.expect_value(t, update(h, &inp).outcome, Outcome.Ok)
	_ = attach(h)
	testing.expect_value(t, st.nested, Outcome.Busy)
	testing.expect_value(t, invalidate(h).outcome, Outcome.Ok)
}

@(test)
map_spec_max_rows :: proc(t: ^testing.T) {
	entries: [p.MAX_ROWS]tm.Entry
	for i in 0 ..< len(entries) {
		entries[i] = tm.Entry{id = fmt.tprintf("vendor_hdr_%d", i), label = "row", kind = .Text}
	}
	view := tm.View{entries = entries[:]}
	if !testing.expect_value(t, p.check_view(view), p.Map_Error.None) {return}
	rows: [p.MAX_ROWS]si.Row
	secs: [1]si.Section
	spec := map_spec(view, &rows, &secs)
	testing.expect_value(t, len(spec.sections[0].rows), 67)
	testing.expect_value(t, spec.sections[0].rows[0].id, p.numeric_id(0))
	testing.expect_value(t, spec.sections[0].rows[66].id, p.numeric_id(66))
}

// ---- mapping -----------------------------------------------------------------------
// Pure mapping checks: no facade call, no application. They build a real model
// view, validate it, map it and compare every produced record with the view.

mapped :: proc(t: ^testing.T, c: ^p.Core, inp: ^tm.Input) -> (v: tm.View, ok: bool) {
	if !testing.expect_value(t, tm.init(&c.model, 9), tm.Error.None) {
		return
	}
	e, _ := tm.update(&c.model, inp, c.scratch[:])
	if !testing.expect_value(t, e, tm.Error.None) {
		return
	}
	ve: tm.Error
	v, ve = tm.view(&c.model)
	if !testing.expect_value(t, ve, tm.Error.None) {
		return
	}
	return v, testing.expect_value(t, p.check_view(v), p.Map_Error.None)
}

expect_pair :: proc(t: ^testing.T, im: tm.Image, pr: si.Image_Pair) {
	if p.image_absent(im) {
		testing.expect(t, len(pr.one.pixels) == 0 && len(pr.two.pixels) == 0)
		testing.expect(t, pr.one.width == 0 && pr.two.width == 0 && pr.one.scale == 0 && pr.two.scale == 0)
		return
	}
	testing.expect_value(t, pr.one.scale, 1.0)
	testing.expect_value(t, pr.two.scale, 2.0)
	testing.expect_value(t, pr.one.width, im.w1)
	testing.expect_value(t, pr.one.height, im.h1)
	testing.expect_value(t, pr.two.width, im.w2)
	testing.expect_value(t, pr.two.height, im.h2)
	testing.expect_value(t, pr.one.template, im.template)
	testing.expect_value(t, pr.two.template, im.template)
	// No copy: the descriptors reference the model's buffers.
	testing.expect(t, raw_data(pr.one.pixels) == raw_data(im.px1) && len(pr.one.pixels) == len(im.px1))
	testing.expect(t, raw_data(pr.two.pixels) == raw_data(im.px2) && len(pr.two.pixels) == len(im.px2))
}

check_mapping :: proc(t: ^testing.T, v: tm.View) {
	rows: [p.MAX_ROWS]si.Row
	secs: [1]si.Section
	spec := map_spec(v, &rows, &secs)
	testing.expect_value(t, spec.title, v.title)
	testing.expect_value(t, spec.tooltip, v.tooltip)
	// The strip carries both scales on Spec.images; Spec.icon stays zero.
	testing.expect(t, spec.icon.width == 0 && spec.icon.height == 0 && len(spec.icon.pixels) == 0)
	expect_pair(t, v.strip, spec.images)
	testing.expect_value(t, len(spec.sections), 1)
	got := spec.sections[0].rows
	ids := make(map[u64]bool, context.temp_allocator)
	gauges := 0
	j := 0
	pending := false
	for e, i in v.entries {
		if e.kind == .Separator {
			pending = j > 0
			continue
		}
		if !p.published(e.id) {continue}
		if pending {
			testing.expect_value(t, got[j].kind, si.Row_Kind.Separator)
			testing.expect(t, got[j].id == 0 && got[j].title == "" && !got[j].enabled && !got[j].checked)
			testing.expect(t, len(got[j].images.one.pixels) == 0 && len(got[j].images.two.pixels) == 0)
			j += 1
			pending = false
		}
		testing.expect_value(t, got[j].kind, si.Row_Kind.Action)
		// Ids keep the original entry position, independent of the compact cursor.
		testing.expect_value(t, got[j].id, u64(i) + 1)
		testing.expect(t, got[j].id != 0 && !(got[j].id in ids))
		ids[got[j].id] = true
		testing.expect(t, got[j].title == e.label || (e.id == "open_settings" && got[j].title == "Settings…"))
		testing.expect_value(t, got[j].enabled, e.enabled)
		testing.expect(t, !got[j].checked)
		expect_pair(t, e.image, got[j].images)
		if e.kind == .Gauge {
			gauges += 1
			testing.expect(t, !p.image_absent(e.image) && !got[j].enabled)
		}
		j += 1
	}
	testing.expect_value(t, len(got), j)
	testing.expect(t, len(got) > 0 && got[0].kind == .Action && got[len(got) - 1].kind == .Action)
	for r, k in got {
		testing.expect(t, r.kind != .Separator || (k > 0 && got[k - 1].kind != .Separator))
	}
	testing.expect(t, gauges <= p.MAX_GAUGES)
}

@(test)
mapping_spec_fields :: proc(t: ^testing.T) {
	c := new(p.Core)
	defer {
		tm.invalidate(&c.model)
		free(c)
	}
	inp := fixture(false)
	v, ok := mapped(t, c, &inp)
	if !ok {
		return
	}
	check_mapping(t, v)
	enabled := 0
	for e in v.entries {
		if e.kind == .Command || e.kind == .Check {
			enabled += int(e.enabled)
		}
	}
	testing.expect(t, enabled > 0)
}

// Every provider and every chart bit: whatever the model projects must map
// without truncation and with both scales.
@(test)
mapping_maximal_fixture :: proc(t: ^testing.T) {
	c := new(p.Core)
	defer {
		tm.invalidate(&c.model)
		free(c)
	}
	provs: [5]tm.Provider
	for i in 0 ..< 5 {
		f := f64(i)
		provs[i] = tm.Provider {
			key = tm.ProviderKey(i),
			status = .Ok,
			five_hour = {present = true, used = {true, 10 + f * 10}, remaining = {true, 90 - f * 10}},
			weekly = {present = true, used = {true, 5 + f}, remaining = {true, 95 - f}},
		}
	}
	inp := fixture(true)
	inp.response_present = true
	inp.providers = provs[:]
	inp.pie_mask = tm.CHART_ELIGIBLE_MASK
	inp.ratio_mask = tm.CHART_ELIGIBLE_MASK
	inp.menu_mask = tm.CHART_ELIGIBLE_MASK
	v, ok := mapped(t, c, &inp)
	if !ok {
		return
	}
	check_mapping(t, v)
	testing.expect(t, v.strip.w1 >= 1 && v.strip.w2 == 2 * v.strip.w1 && v.strip.w2 <= 3682)
	testing.expect(t, len(v.tooltip) <= p.MAX_TOOLTIP)
 tm.invalidate(&c.model)
 inp.system = tm.System_Input{rows = 3, strip = 15, cpu_present = true, cpu_pct = 23, mem_present = true, mem_used = 35, mem_total = 100}
 v, ok = mapped(t, c, &inp)
 if !ok {return}
 check_mapping(t, v)
 testing.expect(t, v.strip.w2 <= 3890)
 found_sep, found_cpu, found_mem := false, false, false
 for e in v.entries {
  if e.id == "sep_system" {found_sep = e.kind == .Separator}
  if e.id == "system_cpu" {found_cpu = !e.enabled}
  if e.id == "system_mem" {found_mem = !e.enabled}
 }
 testing.expect(t, found_sep && found_cpu && found_mem)
}

@(test)
mapping_popover_contract :: proc(t: ^testing.T) {
	for refreshing in ([?]bool{false, true}) {
		// lifetime: this iteration owns the core and all mapped model buffers.
		c, err := new(p.Core)
		if !testing.expect(t, err == nil) {
			return
		}
		defer {
			tm.invalidate(&c.model)
			free(c)
		}
		inp := fixture(false)
		inp.refreshing = refreshing
		v, ok := mapped(t, c, &inp)
		if !ok {
			return
		}
		rows: [p.MAX_ROWS]si.Row
		secs: [1]si.Section
		spec := map_spec(v, &rows, &secs)
		testing.expect(t, spec.popover, "the menu stays open only as a popover")
		primary, kept := 0, 0
		for row in spec.sections[0].rows {
			if row.id != 0 && row.id == spec.primary_action_id {
				primary += 1
				testing.expect_value(t, row.title, "Dashboard")
				testing.expect(t, row.enabled)
			}
			if row.keep_open {
				kept += 1
				testing.expect_value(t, row.title, "Refreshing…" if refreshing else "Refresh")
			}
		}
		testing.expect_value(t, primary, 1)
		testing.expect_value(t, kept, 1)
	}
}

// Product-level view of the installed rows, independent of check_mapping's
// reconstruction: exactly one Settings…, no checkbox rows, and preference ids
// are never admitted.
@(test)
mapping_publishes_one_settings_and_no_preference_rows :: proc(t: ^testing.T) {
	for maximal in 0 ..< 2 {
		c := new(p.Core)
		defer {
			tm.invalidate(&c.model)
			free(c)
		}
		inp := fixture(maximal == 1)
		if maximal == 1 {
			inp.pie_mask = tm.CHART_ELIGIBLE_MASK
			inp.ratio_mask = tm.CHART_ELIGIBLE_MASK
			inp.menu_mask = tm.CHART_ELIGIBLE_MASK
		}
		v, ok := mapped(t, c, &inp)
		if !ok {
			return
		}
		rows: [p.MAX_ROWS]si.Row
		secs: [1]si.Section
		spec := map_spec(v, &rows, &secs)
		settings := 0
		for r in spec.sections[0].rows {
			testing.expect(t, !r.checked, "no checkbox rows in the expanded menu")
			if r.title == "Settings…" {settings += 1}
		}
		testing.expect_value(t, settings, 1)
	}
	for id in ([]string{"show_cost", "cost_only", "pie_codex", "ratio_codex", "launch_at_login", "refresh_interval", "clear_override", ""}) {
		testing.expect(t, !p.published(id), id)
	}
}
