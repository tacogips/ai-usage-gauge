package gauge_app

// Projection identity packing, conservation checks, subday bucketing, and ranked overflow folding.

import "core:mem"
import "core:slice"
import snap "../usage_snapshot"
import SW "../usage_snapshot/windows"
import S "../usage_sources"

reset_projection :: proc(p: ^Projection) {
	p.history_days = 0
	p.codex_quota = {}
	p.limits = {}
	p.now_secs = 0
	p.now_nanos = 0
	p.has_spend = false
	p.spend = {}
	p.used = 0
	p.cell_count = 0
	p.subday_count = 0
	p.today_ordinal = 0
	p.sel_start = {}
	p.sel_end = {}
}

// Intern a (machine, agent, model) triple into `p.pool`, reusing any existing
// identical span already stored in `p.cells` to save pool space.
pack_identity :: proc(p: ^Projection, machine, agent, model: string) -> (spans: [3]Identity_Span, ok: bool) {
	fields := [3]string{machine, agent, model}
	for k in 0 ..< 3 {
		s := fields[k]
		if len(s) == 0 || len(s) > 256 { return {}, false }
		found := false
		for ci in 0 ..< p.cell_count {
			sp := p.cells[ci].key[k]
			if identity_text(p.pool[:], sp) == s {
				spans[k] = sp
				found = true
				break
			}
		}
		if found { continue }
		if u32(len(s)) > IDENTITY_POOL_BYTES - p.used { return {}, false }
		off := p.used
		copy(p.pool[off : off + u32(len(s))], s)
		p.used += u32(len(s))
		spans[k] = Identity_Span{offset = off, length = u16(len(s))}
	}
	return spans, true
}

// Intern an optional string (directory or effort) into `p.pool`, reusing any
// matching span already present in `p.cells` to keep pool usage minimal.
pack_optional_span :: proc(p: ^Projection, text: string, limit: u32, is_effort: bool) -> (span: Identity_Span, ok: bool) {
	if len(text) == 0 { return {}, true }
	if u32(len(text)) > limit { return {}, false }
	for ci in 0 ..< p.cell_count {
		sp := p.cells[ci].effort_span if is_effort else p.cells[ci].dir_span
		if sp.length == u16(len(text)) && identity_text(p.pool[:], sp) == text {
			return sp, true
		}
	}
	if u32(len(text)) > IDENTITY_POOL_BYTES - p.used { return {}, false }
	off := p.used
	copy(p.pool[off : off + u32(len(text))], text)
	p.used += u32(len(text))
	return Identity_Span{offset = off, length = u16(len(text))}, true
}

// copy_projection copies only the active prefix of cells and identity pool.
@(private)
copy_projection :: proc(dst, src: ^Projection) {
	dst.history_days = src.history_days
	dst.codex_quota = src.codex_quota
	dst.limits = src.limits
	dst.now_secs = src.now_secs
	dst.now_nanos = src.now_nanos
	dst.has_spend = src.has_spend
	dst.spend = src.spend
	dst.used = src.used
	dst.cell_count = src.cell_count
	dst.subday_count = src.subday_count
	dst.today_ordinal = src.today_ordinal
	dst.sel_start = src.sel_start
	dst.sel_end = src.sel_end
	if src.cell_count > 0 {
		copy(dst.cells[:src.cell_count], src.cells[:src.cell_count])
	}
	if src.subday_count > 0 {
		copy(dst.subday_cells[:src.subday_count], src.subday_cells[:src.subday_count])
	}
	if src.used > 0 {
		copy(dst.pool[:src.used], src.pool[:src.used])
	}
}

@(private)

add_u64 :: proc(a, b: u64) -> (u64, bool) {
	if a > max(u64) - b { return 0, false }
	return a + b, true
}

@(private)
sum_cells :: proc(proj: ^Projection, today_only: bool, today_ord: i64) -> (inp, outp, cre, rd, tot: u64, cost: SW.Decimal, ok: bool) {
	ok = true
	for ci in 0 ..< proj.cell_count {
		c := &proj.cells[ci]
		if today_only && c.date_ordinal != today_ord { continue }
		v, ok1 := add_u64(inp, c.input)
		v2, ok2 := add_u64(outp, c.output)
		v3, ok3 := add_u64(cre, c.creation)
		v4, ok4 := add_u64(rd, c.read)
		v5, ok5 := add_u64(tot, c.total_tokens)
		if !ok1 || !ok2 || !ok3 || !ok4 || !ok5 { return inp, outp, cre, rd, tot, cost, false }
		inp, outp, cre, rd, tot = v, v2, v3, v4, v5
		added, aerr := SW.decimal_add(cost, c.cost)
		if aerr != .None { return inp, outp, cre, rd, tot, cost, false }
		cost = added
	}
	return
}

@(private)
check_conservation :: proc(proj: ^Projection, totals: snap.Totals, _first_ord: i64, _today_ord: i64) -> Diagnostic {
	d: Diagnostic
	if perr := conservation_diag(proj, totals, false, 0); perr.stage != .None { return perr }
	return d
}

@(private)
check_today_active :: proc(proj: ^Projection, totals: snap.Totals, today_ord: i64) -> Diagnostic {
	return conservation_diag(proj, totals, true, today_ord)
}

@(private)
conservation_diag :: proc(proj: ^Projection, totals: snap.Totals, today_only: bool, today_ord: i64) -> Diagnostic {
	d: Diagnostic
	inp, outp, cre, rd, tot, cost, sums_ok := sum_cells(proj, today_only, today_ord)
	bad := !sums_ok || inp != totals.input || outp != totals.output || cre != totals.creation ||
		rd != totals.read || tot != totals.total_tokens
	if totals.has_cost {
		if SW.decimal_cmp(cost, totals.cost) != 0 { bad = true }
	}
	if bad {
		d.stage = .Projection
		d.code = 10
		set_reason(&d, "Daily totals disagree with selected totals; withheld display")
	}
	return d
}

// Fold_Row is one output row before group_index placement.
@(private)
Fold_Row :: struct {
	model:        string,
	input:        u64,
	output:       u64,
	creation:     u64,
	read:         u64,
	total_tokens: u64,
	cost:         SW.Decimal,
	has_cost:     bool,
	estimated:    bool,
}

@(private)
fold_from_row :: proc(row: ^snap.DailyRow) -> Fold_Row {
	t := row.totals
	return Fold_Row{
		model = row.model, input = t.input, output = t.output, creation = t.creation,
		read = t.read, total_tokens = t.total_tokens, cost = t.cost, has_cost = t.has_cost,
		estimated = t.estimated > 0,
	}
}

// fold_add accumulates src into dst (checked lanes, exact Decimal cost).
@(private)
fold_add :: proc(dst: ^Fold_Row, src: Fold_Row) -> (code: u32) {
	ok: [5]bool
	dst.input, ok[0] = add_u64(dst.input, src.input)
	dst.output, ok[1] = add_u64(dst.output, src.output)
	dst.creation, ok[2] = add_u64(dst.creation, src.creation)
	dst.read, ok[3] = add_u64(dst.read, src.read)
	dst.total_tokens, ok[4] = add_u64(dst.total_tokens, src.total_tokens)
	if !(ok[0] && ok[1] && ok[2] && ok[3] && ok[4]) { return 3 }
	if src.has_cost {
		added, aerr := SW.decimal_add(dst.cost, src.cost)
		if aerr != .None { return 4 }
		dst.cost = added
		dst.has_cost = true
	}
	if src.estimated { dst.estimated = true }
	return 0
}

// emit_fold writes one row into the projection through group_index.
@(private)
emit_fold :: proc(proj: ^Projection, ord: i64, machine, agent: string, fr: Fold_Row) -> Diagnostic {
	d: Diagnostic
	idx, err := group_index(proj, ord, {machine, agent, fr.model})
	if err != 0 {
		d.stage = .Projection; d.code = err
		set_reason(&d, "Invalid daily identity, order or group limit")
		return d
	}
	c := &proj.cells[idx]
	one := Fold_Row{
		input = c.input, output = c.output, creation = c.creation, read = c.read,
		total_tokens = c.total_tokens, cost = c.cost, has_cost = true, estimated = c.estimated,
	}
	if code := fold_add(&one, fr); code != 0 {
		d.stage = .Projection; d.code = code
		set_reason(&d, "Usage total overflow; retry" if code == 3 else "Cost total overflow; retry")
		return d
	}
	if !fr.has_cost && (fr.total_tokens > 0 || fr.input > 0 || fr.output > 0 || fr.creation > 0 || fr.read > 0) {
		d.stage = .Quality; d.code = 5
		set_reason(&d, "Some daily cost is unavailable; retry")
		return d
	}
	c.input, c.output, c.creation, c.read, c.total_tokens = one.input, one.output, one.creation, one.read, one.total_tokens
	c.cost = one.cost
	c.estimated = one.estimated
	return d
}

@(private)
same_key :: proc(a, b: ^snap.DailyRow) -> bool {
	return SW.date_ordinal(a.date) == SW.date_ordinal(b.date) && a.machine == b.machine && a.agent == b.agent
}

// rank_before orders by cost desc, total tokens desc, model asc, then the
// key (day, machine, agent) for full determinism.
@(private)
rank_before :: proc(a, b: ^snap.DailyRow) -> bool {
	if c := SW.decimal_cmp(a.totals.cost, b.totals.cost); c != 0 { return c > 0 }
	if a.totals.total_tokens != b.totals.total_tokens { return a.totals.total_tokens > b.totals.total_tokens }
	if a.model != b.model { return a.model < b.model }
	ao, bo := SW.date_ordinal(a.date), SW.date_ordinal(b.date)
	if ao != bo { return ao < bo }
	if a.machine != b.machine { return a.machine < b.machine }
	return a.agent < b.agent
}

// build_subday_cells packs 15-minute UTC session buckets for the recent window
// [min_ord..=max_ord] into proj.subday_cells, coalescing directory/effort and
// reusing interned identity spans from proj.cells. Best-effort bounded: never
// fails the projection if the subday cap is reached.
@(private)
build_subday_cells :: proc(proj: ^Projection, sessions: []snap.SessionRow, min_ord, max_ord: i64, tz_secs: i64 = 0) {
	if len(sessions) == 0 { return }
	min_secs := min_ord * SW.SECONDS_PER_DAY - tz_secs
	max_secs := (max_ord + 1) * SW.SECONDS_PER_DAY - tz_secs
	// Scan in reverse (newest buckets first) so Today/Yesterday always fit first.
	for i := len(sessions) - 1; i >= 0; i -= 1 {
		row := &sessions[i]
		if row.bucket < min_secs || row.bucket >= max_secs { continue }
		local_bucket := row.bucket + tz_secs
		// Find matching (machine, agent, model) key already interned in proj.cells.
		key: [3]Identity_Span
		found_key := false
		for ci in 0 ..< proj.cell_count {
			c := &proj.cells[ci]
			if identity_text(proj.pool[:], c.key[0]) == row.machine &&
			   identity_text(proj.pool[:], c.key[1]) == row.agent &&
			   identity_text(proj.pool[:], c.key[2]) == row.model {
				key = c.key
				found_key = true
				break
			}
		}
		if !found_key { continue }
		// Coalesce into existing (bucket, key) cell if present.
		idx := -1
		for si in 0 ..< proj.subday_count {
			sc := &proj.subday_cells[si]
			if sc.date_ordinal == local_bucket && sc.key == key {
				idx = si
				break
			}
		}
		if idx < 0 {
			if proj.subday_count >= MAX_SUBDAY_CELLS { break }
			idx = proj.subday_count
			proj.subday_count += 1
			proj.subday_cells[idx] = Cell{date_ordinal = local_bucket, key = key}
		}
		c := &proj.subday_cells[idx]
		t := row.totals
		one := Fold_Row{
			input = c.input, output = c.output, creation = c.creation, read = c.read,
			total_tokens = c.total_tokens, cost = c.cost, has_cost = true, estimated = c.estimated,
		}
		fr := Fold_Row{
			input = t.input, output = t.output, creation = t.creation, read = t.read,
			total_tokens = t.total_tokens, cost = t.cost, has_cost = t.has_cost,
			estimated = t.estimated > 0,
		}
		if fold_add(&one, fr) == 0 {
			c.input, c.output, c.creation, c.read, c.total_tokens = one.input, one.output, one.creation, one.read, one.total_tokens
			c.cost = one.cost
			c.estimated = one.estimated
		}
	}
	// Restore ascending bucket order for deterministic downstream folding.
	for i, j := 0, proj.subday_count - 1; i < j; i, j = i + 1, j - 1 {
		proj.subday_cells[i], proj.subday_cells[j] = proj.subday_cells[j], proj.subday_cells[i]
	}
}

// build_cells fills proj from the in-window daily rows. When the rows fit
// MAX_CELLS they are emitted verbatim. Otherwise deterministic ranked keyed
// overflow folding reserves one slot per (day, machine, agent) key, keeps
// the top-ranked non-"other" models in the remaining slots and coalesces
// everything else (plus any literal "other") into one "other" row per key,
// conserving all five token lanes, exact cost and the estimated flag.
@(private)
build_cells :: proc(proj: ^Projection, daily: []snap.DailyRow, first_ord, last_ord: i64, scratch: mem.Allocator, stop: S.Stop) -> (d: Diagnostic, canceled: bool) {
	rows_in := 0
	keys := 0
	prev: ^snap.DailyRow
	for &row in daily {
		ord := SW.date_ordinal(row.date)
		if ord < first_ord || ord >= last_ord + 1 { continue } // future guard days excluded
		rows_in += 1
		if prev == nil || !same_key(prev, &row) { keys += 1 }
		prev = &row
	}

	if rows_in <= MAX_CELLS {
		for &row in daily {
			if stop_requested(stop) { return {}, true }
			ord := SW.date_ordinal(row.date)
			if ord < first_ord || ord >= last_ord + 1 { continue }
			if d = emit_fold(proj, ord, row.machine, row.agent, fold_from_row(&row)); d.stage != .None { return }
		}
		return
	}

	if keys > MAX_CELLS {
		d.stage = .Projection; d.code = 2
		set_reason(&d, "Invalid daily identity, order or group limit")
		return
	}
	free_slots := MAX_CELLS - keys

	// Rank every non-"other" in-window row globally.
	cand, cerr := make([dynamic]^snap.DailyRow, 0, rows_in, scratch)
	if cerr != nil {
		d.stage = .Allocation; d.code = 5
		set_reason(&d, "Out of memory; retry")
		return
	}
	for &row in daily {
		ord := SW.date_ordinal(row.date)
		if ord < first_ord || ord >= last_ord + 1 { continue }
		if row.model == "other" { continue }
		append(&cand, &row)
	}
	slice.sort_by(cand[:], proc(a, b: ^snap.DailyRow) -> bool { return rank_before(a, b) })
	keep, kerr := make(map[^snap.DailyRow]bool, 0, scratch)
	if kerr != nil {
		d.stage = .Allocation; d.code = 5
		set_reason(&d, "Out of memory; retry")
		return
	}
	defer delete(keep)
	for i in 0 ..< min(free_slots, len(cand)) { keep[cand[i]] = true }

	// Emit per key run in canonical (model asc) order.
	i := 0
	n := len(daily)
	for i < n {
		if stop_requested(stop) { return {}, true }
		ord := SW.date_ordinal(daily[i].date)
		if ord < first_ord || ord >= last_ord + 1 { i += 1; continue }
		j := i + 1
		for j < n && same_key(&daily[i], &daily[j]) { j += 1 }
		out, oerr := make([dynamic]Fold_Row, 0, j - i, scratch)
		if oerr != nil {
			d.stage = .Allocation; d.code = 5
			set_reason(&d, "Out of memory; retry")
			return
		}
		other := Fold_Row{model = "other"}
		has_other := false
		for k in i ..< j {
			row := &daily[k]
			if row.model != "other" && keep[row] {
				append(&out, fold_from_row(row))
				continue
			}
			if code := fold_add(&other, fold_from_row(row)); code != 0 {
				d.stage = .Projection; d.code = code
				set_reason(&d, "Usage total overflow; retry" if code == 3 else "Cost total overflow; retry")
				return
			}
			has_other = true
		}
		if has_other {
			pos := len(out)
			for k in 0 ..< len(out) {
				if out[k].model > "other" { pos = k; break }
			}
			inject_at(&out, pos, other)
		}
		for fr in out[:] {
			if d = emit_fold(proj, ord, daily[i].machine, daily[i].agent, fr); d.stage != .None { return }
		}
		i = j
	}
	return
}


// Called only on the worker's unpublished projection. Any error discards it.
@(private)
group_index :: proc(p: ^Projection, day: i64, key: [3]string) -> (int, u32) {
	limits := IDENTITY_LIMITS
	for value, i in key {
		if len(value) > int(limits[i]) { return -1, 1 }
	}
	n := p.cell_count
	if n > 0 {
		last := &p.cells[n-1]
		if day < last.date_ordinal { return -1, 6 }
		if day == last.date_ordinal {
			equal := true
			for value, i in key {
				old := identity_text(p.pool[:], last.key[i])
				if value < old { return -1, 6 }
				if value > old { equal = false; break }
			}
			if equal { return n-1, 0 }
		}
	}
	if n >= MAX_CELLS { return -1, 2 }
	cell := &p.cells[n]
	cell^ = {}
	cell.date_ordinal = day
	for value, i in key {
		found := false
		for &prior in p.cells[:n] {
			span := prior.key[i]
			if identity_text(p.pool[:], span) == value {
				cell.key[i] = span
				found = true
				break
			}
		}
		if found { continue }
		if p.used > IDENTITY_POOL_BYTES || len(value) > IDENTITY_POOL_BYTES - int(p.used) {
			return -1, 7
		}
		cell.key[i] = {p.used, u16(len(value))}
		copy(p.pool[p.used:], value)
		p.used += u32(len(value))
	}
	p.cell_count += 1
	return n, 0
}
