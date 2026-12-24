#+build darwin
package main

// Snapshot bank construction and projection-to-resident conversion.

import "core:mem"
import gauge ".."
import ra "../../resident_app"

// build_snapshot fills bank `idx` (never the accepted or outstanding bank)
// from coordinator state at `revision`. Provider quotas are published in
// every spend state from in-memory caches, against the live clock.
build_snapshot :: proc(c: ^Ctx, idx: int, revision: u64) -> bool {
	if !build_spend_snapshot(c, idx, revision) { return false }
	b := &c.banks[idx]
	publish_limits(c, b, ctx_now_secs(c))
	// Ready with no observation shows five keyed Unavailable slots.
	if b.snap.content == .Ready { ready_unavailable(b, current_fetch_skip_mask(c)) }
	apply_unauthorized(c, b)
	return true
}

build_spend_snapshot :: proc(c: ^Ctx, idx: int, revision: u64) -> bool {
	b := &c.banks[idx]
	bank_free(b, c.allocator)
	s := &c.state
	b.snap.revision = revision
	// Tray fields are filled through inferred resident/tray types so this
	// entry never names usage_windows (its snapshot twin shares the
	// package name); gauge values convert field by field below.
	tray := &b.snap.tray
	if custom := effective_custom_hours(c); custom > 0 {
		tray.cycle.kind = .CustomHours
		tray.cycle.hours = custom
	} else {
		tray.cycle.kind = .Daily if s.settings.cycle == .Daily else .Weekly
		tray.cycle.hours = 0
	}
	hidden := disabled_source_chart_bits(c.configured_mask, s.settings.enabled_mask) |
	          disabled_fetch_chart_bits(c.fetch_disabled_mask)
	tray.pie_mask = gauge.normalize_pie_mask(s.settings.pie_mask &~ hidden)
	tray.ratio_mask = gauge.normalize_ratio_mask(s.settings.ratio_mask &~ hidden)
	tray.menu_mask = s.settings.menu_mask &~ hidden
	tray.show_cost = s.settings.show_cost
	tray.cost_only = s.settings.cost_only
	tray.default_refresh = s.settings.refresh_secs
	tray.login_enabled = s.settings.login == .On
	tray.approval_required = s.settings.login == .Requires_Approval
	tray.refreshing = c.last_refreshing
	if s.settings.has_budget {
		tray.budget.present = true
		bd := gauge.budget_decimal(s.settings.budget_cents)
		set_decimal(&tray.budget.value, bd.mag, bd.scale, bd.neg)
	}

	switch s.status {
	case .Loading:
		b.snap.content = .Loading
		// Surface stored feedback (e.g. launch-at-login unavailable)
		// via tray.error even while Loading (B2); sample stays absent.
		reason_l := "Loading usage"
		if c.feedback_len > 0 { reason_l = ctx_feedback(c) }
		b.snap.reason = set_bank_reason(b, reason_l)
		if c.feedback_len > 0 {
			tray.error.present = true
			tray.error.value = b.snap.reason
		}
		tray.now.secs = 0
	case .Canceled:
		// Absent tray sample on error/canceled: never leak stale spend
		// from a prior success into tray.sample (B5). Real canceled
		// text outranks transient launch feedback (B2).
		b.snap.content = .Error
		b.snap.reason = set_bank_reason(b, "Refresh canceled; choose Refresh to retry")
		tray.error.present = true
		tray.error.value = b.snap.reason
	case .Error:
		b.snap.content = .Error
		// Real diagnostics (missing/malformed/unpriced/clock) outrank
		// transient launch feedback; feedback is only the fallback
		// when no real error is stored (B2).
		reason := "Usage unavailable; retry shortly"
		if s.has_error {
			reason = gauge.reason_string(&s.last_error)
		} else if c.feedback_len > 0 {
			reason = ctx_feedback(c)
		}
		b.snap.reason = set_bank_reason(b, reason)
		tray.error.present = true
		tray.error.value = b.snap.reason
	case .Ready:
		if !s.has_projection {
			b.snap.content = .Loading
			b.snap.reason = set_bank_reason(b, "Loading usage")
			break
		}
		b.snap.content = .Ready
		// Keep Ready spend (fill_ready below) AND surface stored
		// feedback via tray.error (B2): never wipe feedback_len here,
		// or an unavailable launch would vanish silently in Ready.
		// Feedback clears only on a confirmed launch change.
		b.snap.reason = set_bank_reason(b, ctx_feedback(c) if c.feedback_len > 0 else "")
		if c.feedback_len > 0 {
			tray.error.present = true
			tray.error.value = b.snap.reason
		}
		if !fill_ready(c, b, s.last_projection) { return false }
	}
	return true
}

// set_decimal copies mag/scale/neg field by field into either nominal
// Decimal type without naming usage_windows in this entry.
set_decimal :: proc(dst: ^$T, mag: u128, scale: u8, neg: bool) {
	dst.mag = mag
	dst.scale = scale
	dst.neg = neg
}

fill_ready :: proc(c: ^Ctx, b: ^Bank, proj: ^gauge.Projection) -> bool {
	if !gauge.valid_projection(proj) { return false }
	colors, colors_ok := colors_clone(c.colors, c.allocator)
	if !colors_ok { return false }
	b.colors = colors
	b.snap.source.colors = b.colors
	b.snap.source.status_note = remote_status_note(b.status_note[:], &c.remote_reports, ctx_now_secs(c))
	tray := &b.snap.tray
	tray.now.secs = proj.now_secs
	tray.now.nanos = proj.now_nanos
	tray.now_offset = local_offset(proj.now_secs, c.zone)
	if proj.has_spend {
		tray.sample.present = true
		set_decimal(&tray.sample.spend, proj.spend.mag, proj.spend.scale, proj.spend.neg)
	}
	// 30-day local-calendar table [first_ord, first_ord+30).
	// Yesterday (history_days == 1) is already inside a current (history_days == 0)
	// projection's 30-day daily and 7-day subday windows, so project it immediately
	// without waiting for a disk rescan.
	days, derr := make(Day_Slice, 30, c.allocator)
	if derr != nil || days == nil { return false }
	offs, oerr := make(Offset_Slice, 1, c.allocator)
	if oerr != nil || offs == nil { delete(days, c.allocator); return false }
	eff_history := proj.history_days
	if c.history_days == 1 && proj.history_days == 0 {
		eff_history = 1
	}
	first_ord := proj.today_ordinal - eff_history - 29
	for i in 0 ..< 30 {
		ord := first_ord + i64(i)
		y, mo, d := gauge.ordinal_date(ord)
		day := &days[i]
		day.date.year = y
		day.date.month = mo
		day.date.day = d
		day.start.secs = ord * 86400
		day.start.nanos = 0
		day.end.secs = (ord + 1) * 86400
		day.end.nanos = 0
	}
	offs[0].start.secs = first_ord * 86400
	offs[0].end.secs = (first_ord + 30) * 86400
	offs[0].offset_seconds = 0
	// Reserve whole trailing records for the bank's immutable key bytes.
	// valid_projection bounds both terms by the fixed projection capacities.
	stride :: size_of(type_of(b.sessions[0]))
	extra := (int(proj.used) + stride - 1) / stride
	total_rows := proj.cell_count + proj.subday_count
	sessions, serr := make(Session_Slice, total_rows + extra, c.allocator)
	if serr != nil || (total_rows > 0 && sessions == nil) {
		delete(days, c.allocator)
		delete(offs, c.allocator)
		return false
	}
	keys := mem.slice_to_bytes(sessions[total_rows:])[:proj.used]
	copy(keys, proj.pool[:proj.used])
	for ci in 0 ..< proj.cell_count {
		cell := &proj.cells[ci]
		r := &sessions[ci]
		r.timestamp.secs = cell.date_ordinal * 86400
		r.timestamp.nanos = 0
		r.agent = gauge.identity_text(keys, cell.key[1])
		r.model = gauge.identity_text(keys, cell.key[2])
		set_decimal(&r.cost, cell.cost.mag, cell.cost.scale, cell.cost.neg)
		r.input_tokens = cell.input
		r.output_tokens = cell.output
		r.cache_creation_tokens = cell.creation
		r.cache_read_tokens = cell.read
		r.total_tokens = cell.total_tokens
		r.quality = .SessionEstimated if cell.estimated else .Timestamped
		r.machine = gauge.identity_text(keys, cell.key[0])
		if cell.dir_span.length > 0 {
			r.directory = {present = true, value = gauge.identity_text(keys, cell.dir_span)}
		}
		if cell.effort_span.length > 0 {
			r.effort = {present = true, value = gauge.identity_text(keys, cell.effort_span)}
		}
	}
	for si in 0 ..< proj.subday_count {
		cell := &proj.subday_cells[si]
		r := &sessions[proj.cell_count + si]
		r.timestamp.secs = cell.date_ordinal
		r.timestamp.nanos = 0
		r.agent = gauge.identity_text(keys, cell.key[1])
		r.model = gauge.identity_text(keys, cell.key[2])
		set_decimal(&r.cost, cell.cost.mag, cell.cost.scale, cell.cost.neg)
		r.input_tokens = cell.input
		r.output_tokens = cell.output
		r.cache_creation_tokens = cell.creation
		r.cache_read_tokens = cell.read
		r.total_tokens = cell.total_tokens
		r.quality = .SessionEstimated if cell.estimated else .Timestamped
		r.machine = gauge.identity_text(keys, cell.key[0])
		if cell.dir_span.length > 0 {
			r.directory = {present = true, value = gauge.identity_text(keys, cell.dir_span)}
		}
		if cell.effort_span.length > 0 {
			r.effort = {present = true, value = gauge.identity_text(keys, cell.effort_span)}
		}
	}
	b.days = days
	b.offsets = offs
	b.snap.source.history_days = eff_history
	b.snap.source.tz_label = "UTC" if c.worker.fixed_now else local_tz_label(proj.now_secs, b.tz_buf[:])
	b.snap.source.table.days = days
	b.snap.source.offsets = offs
	b.snap.source.end.secs = (first_ord + 30) * 86400
	b.snap.source.end.nanos = 0
	b.sessions = sessions
	b.snap.source.sessions = sessions[:proj.cell_count]
	b.snap.source.subday_sessions = sessions[proj.cell_count : total_rows] if proj.subday_count > 0 else nil
	return true
}

panel_to_resident :: proc(p: ^gauge.Panel_State, in_flight: bool, configured_mask: u32) -> ra.Settings_Panel {
	out: ra.Settings_Panel
	out.active = p.active
	out.focus = .Budget
	switch p.focus {
	case .Budget: out.focus = .Budget
	case .Interval: out.focus = .Interval
	case .Cycle: out.focus = .Cycle
	case .Sources: out.focus = .Sources
	case .Apply: out.focus = .Apply
	case .Cancel_Edit: out.focus = .Cancel_Edit
	case .Cancel_Refresh: out.focus = .Cancel_Refresh
	case .Back: out.focus = .Back
	}
	copy(out.budget_text[:], p.budget_text[:p.budget_len])
	out.budget_len = p.budget_len
	out.budget_blank = p.budget_blank
	copy(out.interval_text[:], p.interval_text[:p.interval_len])
	out.interval_len = p.interval_len
	out.cycle_weekly = p.cycle_weekly
	out.enabled_mask = p.enabled_mask
	out.configured_mask = configured_mask
	out.in_flight = in_flight
	copy(out.error[:], p.error[:p.error_len])
	out.error_len = p.error_len
	copy(out.feedback[:], p.feedback[:p.feedback_len])
	out.feedback_len = p.feedback_len
	out.refresh_default = gauge.DEFAULT_REFRESH_SECS
	out.refresh_min = gauge.MIN_REFRESH_SECS
	out.refresh_max = gauge.MAX_REFRESH_SECS
	return out
}

