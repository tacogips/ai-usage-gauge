#+test
package usage_windows

import "core:testing"

// Differential tests against an independent exact scan.
//
// The oracle below deliberately shares no helper with production: it walks the
// boundary table linearly, rescans the original rows for every candidate key
// and window, compares instants as flat i128 nanoseconds, orders strings with
// its own byte loop, and does all arithmetic with integer micro-dollars and
// i128 fractions. Costs are generated as exact micro-dollar integers, so the
// oracle needs no decimal type at all. Only synthetic rows are used and every
// seed is fixed.

// ------------------------------------------------------------------ arithmetic

Rat :: struct {
	n: i128, // micro-dollars
	d: i128, // positive
}

oracle_gcd :: proc(a, b: i128) -> i128 {
	x := a
	y := b
	if x < 0 {
		x = -x
	}
	if y < 0 {
		y = -y
	}
	for y != 0 {
		t := x % y
		x = y
		y = t
	}
	return x
}

rat_make :: proc(n, d: i128) -> Rat {
	g := oracle_gcd(n, d)
	if g == 0 {
		return Rat{0, 1}
	}
	return Rat{n / g, d / g}
}

rat_add :: proc(a, b: Rat) -> Rat {
	return rat_make(a.n * b.d + b.n * a.d, a.d * b.d)
}

rat_sub :: proc(a, b: Rat) -> Rat {
	return rat_make(a.n * b.d - b.n * a.d, a.d * b.d)
}

rat_int :: proc(n: i64) -> Rat {
	return Rat{i128(n), 1}
}

// Dollars as (coefficient, scale) when the fraction terminates within 28
// places. ok=false means a faithful decimal would need rounding.
rat_to_decimal :: proc(r: Rat) -> (coef: i128, scale: int, ok: bool) {
	d := r.d
	twos := 0
	fives := 0
	for d % 2 == 0 {
		d /= 2
		twos += 1
	}
	for d % 5 == 0 {
		d /= 5
		fives += 1
	}
	if d != 1 {
		return 0, 0, false
	}
	m := twos
	if fives > m {
		m = fives
	}
	n := r.n
	for _ in 0 ..< m - twos {
		n *= 2
	}
	for _ in 0 ..< m - fives {
		n *= 5
	}
	s := 6 + m
	for s > 0 && n != 0 && n % 10 == 0 {
		n /= 10
		s -= 1
	}
	if n == 0 {
		return 0, 0, true
	}
	return n, s, s <= 28
}

rat_matches :: proc(r: Rat, d: Decimal) -> bool {
	coef, scale, ok := rat_to_decimal(r)
	if !ok {
		return false
	}
	want := i128(d.mag)
	if d.neg {
		want = -want
	}
	return coef == want && (coef == 0 || scale == int(d.scale))
}

micros_dec :: proc(m: i64) -> Decimal {
	d, _ := decimal_make(u128(m), 6, false)
	return d
}

dec_micros :: proc(d: Decimal) -> i128 {
	assert(d.scale <= 6, "oracle costs carry at most six fractional digits")
	v := i128(d.mag)
	for _ in 0 ..< 6 - int(d.scale) {
		v *= 10
	}
	if d.neg {
		return -v
	}
	return v
}

ons :: proc(t: Instant) -> i128 {
	return i128(t.secs) * 1_000_000_000 + i128(t.nanos)
}

oracle_str_lt :: proc(a, b: string) -> bool {
	i := 0
	for i < len(a) && i < len(b) {
		if a[i] != b[i] {
			return a[i] < b[i]
		}
		i += 1
	}
	return len(a) < len(b)
}

oracle_date_lt :: proc(a, b: Date) -> bool {
	if a.year != b.year {
		return a.year < b.year
	}
	if a.month != b.month {
		return a.month < b.month
	}
	return a.day < b.day
}

oracle_date_eq :: proc(a, b: Date) -> bool {
	return a.year == b.year && a.month == b.month && a.day == b.day
}

oracle_dir_ok :: proc(dirs: []string, d: OptString) -> bool {
	if len(dirs) == 0 {
		return true
	}
	if !d.present {
		return false
	}
	for x in dirs {
		if x == d.value {
			return true
		}
	}
	return false
}

// -------------------------------------------------------------------- the case

Case :: struct {
	days:         []DayBoundary,
	raw:          []PricedEvent,
	raw_micros:   []i64,
	daily:        []DailyRecord,
	daily_micros: []i64,
	sessions:     []SessionRecord,
	sess_micros:  []i64,
	legacy:       []Date,
	today:        Date,
	floor:        Date,
	has_wm:       bool,
	wm:           Instant,
}

case_destroy :: proc(c: ^Case) {
	delete(c.days)
	delete(c.raw)
	delete(c.raw_micros)
	delete(c.daily)
	delete(c.daily_micros)
	delete(c.sessions)
	delete(c.sess_micros)
	delete(c.legacy)
}

case_inputs :: proc(c: ^Case) -> RollingInputs {
	return RollingInputs {
		local_raw_events = c.raw,
		daily_metrics = c.daily,
		session_metrics = c.sessions,
		legacy_local_days = c.legacy,
		today = c.today,
		retention_floor = c.floor,
		has_watermark = c.has_wm,
		live_day_watermark = c.wm,
	}
}

// Day of a timestamp by linear scan; -1 when uncovered.
oracle_day_of :: proc(days: []DayBoundary, ts: Instant) -> int {
	for i in 0 ..< len(days) {
		if ons(days[i].start) <= ons(ts) && ons(ts) < ons(days[i].end) {
			return i
		}
	}
	return -1
}

oracle_in :: proc(ts: Instant, lo, hi: Instant) -> bool {
	return ons(lo) <= ons(ts) && ons(ts) < ons(hi)
}

// The reference semantics of selected_period_cost, written as nested scans
// that follow the behavioural description rather than the production code.
oracle_selected :: proc(
	c: ^Case,
	custom: bool,
	start, end: Instant,
	dirs: []string,
) -> (
	total: Rat,
	inexact: bool,
	missing: bool,
) {
	total = Rat{0, 1}
	if ons(start) >= ons(end) {
		return
	}
	n := len(c.days)
	if n == 0 || ons(start) < ons(c.days[0].start) || ons(end) > ons(c.days[n - 1].end) {
		missing = true
		return
	}
	first := -1
	last := -1
	for i in 0 ..< n {
		if ons(c.days[i].start) < ons(end) && ons(c.days[i].end) > ons(start) {
			if first < 0 {
				first = i
			}
			last = i
		}
	}

	for k in 0 ..< len(c.sessions) {
		s := c.sessions[k]
		if s.machine != "local" && oracle_in(s.timestamp, start, end) && oracle_dir_ok(dirs, s.directory) {
			total = rat_add(total, rat_int(c.sess_micros[k]))
		}
	}

	for i := first; i <= last; i += 1 {
		day := c.days[i]
		is_today := oracle_date_eq(day.date, c.today)
		interior := custom && i > first && i < last && oracle_date_lt(day.date, c.floor)
		if interior {
			if len(dirs) == 0 {
				for k in 0 ..< len(c.daily) {
					r := c.daily[k]
					if r.machine == "local" && oracle_date_eq(r.date, day.date) {
						total = rat_add(total, rat_int(c.daily_micros[k]))
					}
				}
			} else {
				for k in 0 ..< len(c.sessions) {
					s := c.sessions[k]
					if s.machine == "local" && oracle_in(s.timestamp, day.start, day.end) && s.directory.present && oracle_dir_ok(dirs, s.directory) {
						total = rat_add(total, rat_int(c.sess_micros[k]))
					}
				}
			}
			continue
		}

		// Candidate keys: every (agent, model) seen in any local source.
		keys := make([dynamic][2]string)
		defer delete(keys)
		oracle_add_key :: proc(keys: ^[dynamic][2]string, a, m: string) {
			for k in keys^ {
				if k[0] == a && k[1] == m {
					return
				}
			}
			append(keys, [2]string{a, m})
		}
		for r in c.raw {
			if oracle_in(r.timestamp, day.start, day.end) {
				oracle_add_key(&keys, r.agent, r.model)
			}
		}
		for r in c.daily {
			if r.machine == "local" && oracle_date_eq(r.date, day.date) {
				oracle_add_key(&keys, r.agent, r.model)
			}
		}
		for s in c.sessions {
			if s.machine == "local" && oracle_in(s.timestamp, day.start, day.end) {
				oracle_add_key(&keys, s.agent, s.model)
			}
		}
		for a in 1 ..< len(keys) { 	// insertion sort by (agent, model)
			x := keys[a]
			b := a
			for b > 0 && (oracle_str_lt(x[0], keys[b - 1][0]) || (x[0] == keys[b - 1][0] && oracle_str_lt(x[1], keys[b - 1][1]))) {
				keys[b] = keys[b - 1]
				b -= 1
			}
			keys[b] = x
		}

		legacy_day := false
		if !is_today {
			for d in c.legacy {
				if oracle_date_eq(d, day.date) {
					legacy_day = true
				}
			}
		}

		for key in keys {
			raw_k := make([dynamic]int)
			defer delete(raw_k)
			daily_k := make([dynamic]int)
			defer delete(daily_k)
			sess_k := make([dynamic]int)
			defer delete(sess_k)
			for k in 0 ..< len(c.raw) {
				r := c.raw[k]
				if oracle_in(r.timestamp, day.start, day.end) && r.agent == key[0] && r.model == key[1] {
					append(&raw_k, k)
				}
			}
			for k in 0 ..< len(c.daily) {
				r := c.daily[k]
				if r.machine == "local" && oracle_date_eq(r.date, day.date) && r.agent == key[0] && r.model == key[1] {
					append(&daily_k, k)
				}
			}
			for k in 0 ..< len(c.sessions) {
				s := c.sessions[k]
				if s.machine == "local" && oracle_in(s.timestamp, day.start, day.end) && s.agent == key[0] && s.model == key[1] {
					append(&sess_k, k)
				}
			}

			sum_sessions :: proc(c: ^Case, idx: []int, start, end: Instant, dirs: []string, below_wm: bool, wm: Instant) -> Rat {
				t := Rat{0, 1}
				for k in idx {
					s := c.sessions[k]
					if !oracle_in(s.timestamp, start, end) || !oracle_dir_ok(dirs, s.directory) {
						continue
					}
					if below_wm && !(ons(s.timestamp) < ons(wm)) {
						continue
					}
					t = rat_add(t, rat_int(c.sess_micros[k]))
				}
				return t
			}
			sum_raw :: proc(c: ^Case, idx: []int, start, end: Instant, dirs: []string, from_wm: bool, wm: Instant) -> Rat {
				t := Rat{0, 1}
				for k in idx {
					r := c.raw[k]
					if !oracle_in(r.timestamp, start, end) || !oracle_dir_ok(dirs, r.directory) {
						continue
					}
					if from_wm && !(ons(r.timestamp) >= ons(wm)) {
						continue
					}
					t = rat_add(t, rat_int(c.raw_micros[k]))
				}
				return t
			}

			part := Rat{0, 1}
			if is_today {
				if c.has_wm {
					part = rat_add(sum_sessions(c, sess_k[:], start, end, dirs, true, c.wm), sum_raw(c, raw_k[:], start, end, dirs, true, c.wm))
				} else if len(raw_k) == 0 && len(sess_k) > 0 {
					part = sum_sessions(c, sess_k[:], start, end, dirs, false, c.wm)
				} else {
					part = sum_raw(c, raw_k[:], start, end, dirs, false, c.wm)
				}
			} else if !legacy_day && !c.has_wm && len(raw_k) > 0 {
				part = sum_raw(c, raw_k[:], start, end, dirs, false, c.wm)
			} else if !legacy_day {
				part = sum_sessions(c, sess_k[:], start, end, dirs, false, c.wm)
			} else {
				// Legacy: classify the whole partition, then allocate.
				complete := false
				if len(raw_k) > 0 && len(daily_k) > 0 {
					exp: [4]i128
					act: [4]i128
					cost_d: i64
					cost_r: i64
					for k in daily_k {
						exp[0] += i128(c.daily[k].input_tokens)
						exp[1] += i128(c.daily[k].output_tokens)
						exp[2] += i128(c.daily[k].cache_creation_tokens)
						exp[3] += i128(c.daily[k].cache_read_tokens)
						cost_d += c.daily_micros[k]
					}
					for k in raw_k {
						act[0] += i128(c.raw[k].input_tokens)
						act[1] += i128(c.raw[k].output_tokens)
						act[2] += i128(c.raw[k].cache_creation_tokens)
						act[3] += i128(c.raw[k].cache_read_tokens)
						cost_r += c.raw_micros[k]
					}
					positive := exp[0] > 0 || exp[1] > 0 || exp[2] > 0 || exp[3] > 0
					same := exp[0] == act[0] && exp[1] == act[1] && exp[2] == act[2] && exp[3] == act[3]
					complete = same && (positive || (cost_d == 0 && cost_r == 0))
				}
				if !complete {
					part = sum_sessions(c, sess_k[:], start, end, dirs, false, c.wm)
				} else {
					cached: i64
					rawsum: i64
					for k in daily_k {
						cached += c.daily_micros[k]
					}
					for k in raw_k {
						rawsum += c.raw_micros[k]
					}
					allocated := Rat{0, 1}
					selected := Rat{0, 1}
					bad := false
					for pos in 0 ..< len(raw_k) {
						k := raw_k[pos]
						share: Rat
						if pos == len(raw_k) - 1 {
							share = rat_sub(rat_int(cached), allocated)
						} else if rawsum == 0 {
							share = Rat{0, 1}
						} else {
							share = rat_make(i128(cached) * i128(c.raw_micros[k]), i128(rawsum))
							if _, _, ok := rat_to_decimal(share); !ok {
								// A non-terminating share is an error for the whole
								// query. Stop here so that denominators of different
								// primes never accumulate and overflow i128.
								bad = true
								break
							}
						}
						allocated = rat_add(allocated, share)
						r := c.raw[k]
						if oracle_in(r.timestamp, start, end) && oracle_dir_ok(dirs, r.directory) {
							selected = rat_add(selected, share)
						}
					}
					if bad {
						inexact = true
					} else {
						part = selected
					}
				}
			}
			total = rat_add(total, part)
		}
	}
	return
}

// ------------------------------------------------------------------- generator

Rng :: struct {
	state: u64,
}

rng_next :: proc(r: ^Rng) -> u64 {
	x := r.state
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	r.state = x
	return x
}

rng_below :: proc(r: ^Rng, n: int) -> int {
	return int(rng_next(r) % u64(n))
}

rng_chance :: proc(r: ^Rng, percent: int) -> bool {
	return rng_below(r, 100) < percent
}

oracle_cost_table := [8]i64{0, 250_000, 500_000, 1_000_000, 2_000_000, 3_000_000, 4_000_000, 8_000_000}
oracle_agents := [2]string{"a", "b"}
oracle_models := [2]string{"m1", "m2"}

rand_dir :: proc(r: ^Rng) -> OptString {
	switch rng_below(r, 5) {
	case 0, 1:
		return OptString{}
	case 2:
		return some_string("")
	case 3:
		return some_string("d1")
	}
	return some_string("d2")
}

rand_instant :: proc(r: ^Rng, days: []DayBoundary) -> Instant {
	n := len(days)
	i := rng_below(r, n + 2) - 1 // -1 and n fall outside the table
	if i < 0 {
		return Instant{secs = days[0].start.secs - i64(rng_below(r, 7200)), nanos = 0}
	}
	if i >= n {
		return Instant{secs = days[n - 1].end.secs + i64(rng_below(r, 7200)), nanos = 0}
	}
	d := days[i]
	if rng_chance(r, 25) {
		// A boundary, one nanosecond either side of it, or exactly on it.
		base := d.start
		if rng_chance(r, 50) {
			base = d.end
		}
		switch rng_below(r, 3) {
		case 0:
			return base
		case 1:
			if base.nanos > 0 {
				return Instant{base.secs, base.nanos - 1}
			}
			return Instant{base.secs - 1, 999_999_999}
		}
		return Instant{base.secs, base.nanos + 1}
	}
	length := d.end.secs - d.start.secs
	nanos := u32(0)
	if rng_chance(r, 30) {
		nanos = u32(rng_below(r, 1000)) * 1000
	}
	return Instant{secs = d.start.secs + i64(rng_below(r, int(length))), nanos = nanos}
}

gen_case :: proc(r: ^Rng) -> Case {
	c: Case
	first_dates := [3]Date{{2026, 10, 28}, {2026, 3, 5}, {2026, 6, 1}}
	zone: Zone_Proc = ny_zone
	switch rng_below(r, 4) {
	case 0:
		zone = utc_zone
	case 1:
		zone = ny_zone
	case 2:
		zone = tokyo_zone
	case 3:
		zone = kolkata_zone
	}
	c.days = build_days(first_dates[rng_below(r, 3)], 10, zone)
	n := len(c.days)

	n_raw := rng_below(r, 25)
	c.raw = make([]PricedEvent, n_raw)
	c.raw_micros = make([]i64, n_raw)
	for i in 0 ..< n_raw {
		m := oracle_cost_table[rng_below(r, 8)]
		c.raw_micros[i] = m
		c.raw[i] = PricedEvent {
			timestamp    = rand_instant(r, c.days),
			agent        = oracle_agents[rng_below(r, 2)],
			model        = oracle_models[rng_below(r, 2)],
			session_id   = "s",
			input_tokens = u64(rng_below(r, 3)),
			directory    = rand_dir(r),
			cost         = micros_dec(m),
		}
	}

	daily_rows := make([dynamic]DailyRecord)
	daily_micros := make([dynamic]i64)
	for di in 0 ..< n {
		for a in 0 ..< 2 {
			for mo in 0 ..< 2 {
				tokens: u64
				seen := false
				for row in c.raw {
					if oracle_day_of(c.days, row.timestamp) == di && row.agent == oracle_agents[a] && row.model == oracle_models[mo] {
						tokens += row.input_tokens
						seen = true
					}
				}
				if (seen && rng_chance(r, 65)) || rng_chance(r, 4) {
					if seen && rng_chance(r, 20) {
						tokens += 1
					}
					m := oracle_cost_table[rng_below(r, 8)]
					append(&daily_micros, m)
					row := DailyRecord {
						date         = c.days[di].date,
						agent        = oracle_agents[a],
						model        = oracle_models[mo],
						cost         = micros_dec(m),
						input_tokens = tokens,
						total_tokens = tokens,
						machine      = LOCAL_MACHINE,
					}
					if rng_chance(r, 8) {
						row.machine = "box" // remote daily rows must be ignored
					}
					append(&daily_rows, row)
				}
			}
		}
	}
	c.daily = daily_rows[:]
	c.daily_micros = daily_micros[:]

	n_sess := rng_below(r, 15)
	c.sessions = make([]SessionRecord, n_sess)
	c.sess_micros = make([]i64, n_sess)
	for i in 0 ..< n_sess {
		m := oracle_cost_table[rng_below(r, 8)]
		c.sess_micros[i] = m
		machine := LOCAL_MACHINE
		if rng_chance(r, 20) {
			machine = "box"
		}
		c.sessions[i] = SessionRecord {
			timestamp = rand_instant(r, c.days),
			agent     = oracle_agents[rng_below(r, 2)],
			model     = oracle_models[rng_below(r, 2)],
			cost      = micros_dec(m),
			machine   = machine,
			directory = rand_dir(r),
		}
	}

	legacy := make([dynamic]Date)
	for d in c.days {
		if rng_chance(r, 25) {
			append(&legacy, d.date)
		}
	}
	c.legacy = legacy[:]

	ti := rng_below(r, n + 1)
	if ti == n {
		c.today = Date{2030, 1, 1}
	} else {
		c.today = c.days[ti].date
		if rng_chance(r, 50) {
			day := c.days[ti]
			quarters := int((day.end.secs - day.start.secs) / 900)
			c.has_wm = true
			c.wm = Instant{secs = day.start.secs + 900 * i64(rng_below(r, quarters + 1))}
		}
	}
	c.floor = c.days[rng_below(r, n)].date
	return c
}

rand_dirs :: proc(r: ^Rng) -> []string {
	pool := [4]string{"d1", "d2", "", "zz"}
	n := rng_below(r, 4)
	out := make([]string, n)
	for i in 0 ..< n {
		out[i] = pool[rng_below(r, 4)]
	}
	return out
}

check_query :: proc(t: ^testing.T, c: ^Case, seed: u64, q: int, custom: bool, start, end: Instant, dirs: []string) {
	table := DayTable{c.days}
	cycle := Cycle{kind = .Daily}
	if custom {
		cycle = Cycle{kind = .CustomHours, hours = 1}
	}
	want, inexact, missing := oracle_selected(c, custom, start, end, dirs)
	got, err := selected_period_cost(cycle, start, end, case_inputs(c), table, dirs)
	if missing {
		testing.expectf(t, err == .MissingBoundary, "seed %d query %d: want MissingBoundary, got %v", seed, q, err)
		return
	}
	if inexact {
		testing.expectf(t, err == .InexactCost, "seed %d query %d: want InexactCost, got %v", seed, q, err)
		return
	}
	testing.expectf(t, err == .None, "seed %d query %d: unexpected error %v", seed, q, err)
	testing.expectf(
		t,
		rat_matches(want, got),
		"seed %d query %d custom=%v start=%v end=%v dirs=%v: oracle %v, production %v/%v",
		seed,
		q,
		custom,
		start,
		end,
		dirs,
		want,
		got.mag,
		got.scale,
	)
}

@(test)
test_differential_selected_period :: proc(t: ^testing.T) {
	for seed in u64(1) ..= u64(250) {
		rng := Rng{state = seed * 0x9E37_79B9_7F4A_7C15 + 1}
		c := gen_case(&rng)
		// Several overlapping and nested windows over the same inputs.
		for q in 0 ..< 8 {
			a := rand_instant(&rng, c.days)
			b := rand_instant(&rng, c.days)
			if q % 4 == 3 && ons(a) > ons(b) {
				a, b = b, a // keep a share of non-reversed windows
			}
			dirs := rand_dirs(&rng)
			check_query(t, &c, seed, q, rng_chance(&rng, 50), a, b, dirs)
			if q % 2 == 0 {
				// A nested window of the same query.
				mid := rand_instant(&rng, c.days)
				if ons(a) <= ons(mid) && ons(mid) <= ons(b) {
					check_query(t, &c, seed, q, true, a, mid, dirs)
					check_query(t, &c, seed, q, true, mid, b, dirs)
				}
			}
			delete(dirs)
		}
		// Empty and full-span windows.
		check_query(t, &c, seed, 100, false, c.days[2].start, c.days[2].start, nil)
		check_query(t, &c, seed, 101, true, c.days[0].start, c.days[len(c.days) - 1].end, nil)
		check_query(t, &c, seed, 102, true, c.days[1].start, c.days[7].end, []string{"d1", "d1"})
		case_destroy(&c)
	}
}

// Rows of one generated case also feed the plain exact scans.
@(test)
test_differential_exact_scans :: proc(t: ^testing.T) {
	for seed in u64(1) ..= u64(120) {
		rng := Rng{state = seed * 0xD1B5_4A32_D192_ED03 + 7}
		c := gen_case(&rng)
		for q in 0 ..< 10 {
			a := rand_instant(&rng, c.days)
			b := rand_instant(&rng, c.days)
			dirs := rand_dirs(&rng)
			want := Rat{0, 1}
			want_s := Rat{0, 1}
			for k in 0 ..< len(c.raw) {
				if oracle_in(c.raw[k].timestamp, a, b) && oracle_dir_ok(dirs, c.raw[k].directory) {
					want = rat_add(want, rat_int(c.raw_micros[k]))
				}
			}
			for k in 0 ..< len(c.sessions) {
				if oracle_in(c.sessions[k].timestamp, a, b) && oracle_dir_ok(dirs, c.sessions[k].directory) {
					want_s = rat_add(want_s, rat_int(c.sess_micros[k]))
				}
			}
			got, err := exact_event_cost(c.raw, a, b, dirs)
			testing.expectf(t, err == .None, "seed %d: exact_event_cost error %v", seed, err)
			testing.expectf(t, rat_matches(want, got), "seed %d q %d: exact events %v vs %v", seed, q, want, got)
			gs, es := exact_session_cost(c.sessions, a, b, dirs)
			testing.expectf(t, es == .None, "seed %d: exact_session_cost error %v", seed, es)
			testing.expectf(t, rat_matches(want_s, gs), "seed %d q %d: exact sessions %v vs %v", seed, q, want_s, gs)
			delete(dirs)
		}
		case_destroy(&c)
	}
}

// Split additivity for a fixed authority: when the source rule for each
// partition does not depend on the window endpoints (non-custom cycle, no
// watermark, no legacy days), adjacent windows add up.
@(test)
test_differential_split_additivity_fixed_authority :: proc(t: ^testing.T) {
	for seed in u64(1) ..= u64(150) {
		rng := Rng{state = seed * 0xA24B_AED4_963E_E407 + 3}
		c := gen_case(&rng)
		c.has_wm = false
		delete(c.legacy)
		c.legacy = nil
		table := DayTable{c.days}
		lo := c.days[1].start
		hi := c.days[8].end
		for q in 0 ..< 6 {
			mid := rand_instant(&rng, c.days)
			if !(ons(lo) <= ons(mid) && ons(mid) <= ons(hi)) {
				continue
			}
			dirs := rand_dirs(&rng)
			whole, e0 := selected_period_cost(Cycle{kind = .Daily}, lo, hi, case_inputs(&c), table, dirs)
			left, e1 := selected_period_cost(Cycle{kind = .Daily}, lo, mid, case_inputs(&c), table, dirs)
			right, e2 := selected_period_cost(Cycle{kind = .Daily}, mid, hi, case_inputs(&c), table, dirs)
			testing.expectf(t, e0 == .None && e1 == .None && e2 == .None, "seed %d: %v %v %v", seed, e0, e1, e2)
			if e0 == .None && e1 == .None && e2 == .None {
				// Each partition's source depends on whether raw exists on the
				// day, not on the window, except for the cached-session
				// timestamp test, which is itself additive.
				sum, e3 := decimal_add(left, right)
				testing.expect_value(t, e3, Error.None)
				testing.expectf(t, sum == whole, "seed %d q %d: %v + %v != %v", seed, q, left, right, whole)
			}
			delete(dirs)
		}
		case_destroy(&c)
	}
}

// ------------------------------------------------------------- aggregation

Oracle_Group :: struct {
	bucket: i64,
	day:    int,
	agent:  string,
	model:  string,
	dir:    OptString,
	effort: OptString,
	micros: i64,
	tok:    [4]u64,
}

oracle_opt_eq :: proc(a, b: OptString) -> bool {
	return a.present == b.present && (!a.present || a.value == b.value)
}

oracle_opt_lt :: proc(a, b: OptString) -> bool {
	if a.present != b.present {
		return !a.present
	}
	return a.present && oracle_str_lt(a.value, b.value)
}

@(test)
test_differential_aggregate_events :: proc(t: ^testing.T) {
	for seed in u64(1) ..= u64(120) {
		rng := Rng{state = seed * 0x2545_F491_4F6C_DD1D + 11}
		c := gen_case(&rng)
		// Keep only events inside the table and give them varied tokens.
		kept := make([dynamic]PricedEvent)
		kept_micros := make([dynamic]i64)
		for k in 0 ..< len(c.raw) {
			if oracle_day_of(c.days, c.raw[k].timestamp) >= 0 {
				e := c.raw[k]
				e.output_tokens = u64(rng_below(&rng, 4))
				e.cache_read_tokens = u64(rng_below(&rng, 2))
				if rng_chance(&rng, 30) {
					e.effort = some_string("high")
				}
				append(&kept, e)
				append(&kept_micros, c.raw_micros[k])
			}
		}
		events := kept[:]
		table := DayTable{c.days}
		agg, err := aggregate_events(events, table)
		testing.expectf(t, err == .None, "seed %d: aggregate error %v", seed, err)

		// Independent grouping by linear search.
		sgroups := make([dynamic]Oracle_Group)
		dgroups := make([dynamic]Oracle_Group)
		for k in 0 ..< len(events) {
			e := events[k]
			secs := e.timestamp.secs
			rem := secs % 900
			if rem < 0 {
				rem += 900
			}
			bucket := secs - rem
			day := oracle_day_of(c.days, e.timestamp)
			found := false
			for &g in sgroups {
				if g.bucket == bucket && g.agent == e.agent && g.model == e.model && oracle_opt_eq(g.dir, e.directory) && oracle_opt_eq(g.effort, e.effort) {
					g.micros += kept_micros[k]
					g.tok[0] += e.input_tokens
					g.tok[1] += e.output_tokens
					g.tok[2] += e.cache_creation_tokens
					g.tok[3] += e.cache_read_tokens
					found = true
					break
				}
			}
			if !found {
				append(&sgroups, Oracle_Group{bucket, 0, e.agent, e.model, e.directory, e.effort, kept_micros[k], {e.input_tokens, e.output_tokens, e.cache_creation_tokens, e.cache_read_tokens}})
			}
			found = false
			for &g in dgroups {
				if g.day == day && g.agent == e.agent && g.model == e.model {
					g.micros += kept_micros[k]
					g.tok[0] += e.input_tokens
					g.tok[1] += e.output_tokens
					g.tok[2] += e.cache_creation_tokens
					g.tok[3] += e.cache_read_tokens
					found = true
					break
				}
			}
			if !found {
				append(&dgroups, Oracle_Group{0, day, e.agent, e.model, {}, {}, kept_micros[k], {e.input_tokens, e.output_tokens, e.cache_creation_tokens, e.cache_read_tokens}})
			}
		}

		testing.expect_value(t, len(agg.sessions), len(sgroups))
		testing.expect_value(t, len(agg.daily), len(dgroups))
		total_s: i128
		for row, i in agg.sessions {
			total_s += dec_micros(row.cost)
			testing.expect_value(t, row.machine, LOCAL_MACHINE)
			testing.expect_value(t, row.quality, Quality.Timestamped)
			testing.expect_value(t, row.timestamp.nanos, u32(0))
			testing.expect_value(t, row.timestamp.secs % 900, i64(0))
			if i > 0 {
				p := agg.sessions[i - 1]
				before := p.timestamp.secs < row.timestamp.secs
				if p.timestamp.secs == row.timestamp.secs {
					if p.agent != row.agent {
						before = oracle_str_lt(p.agent, row.agent)
					} else if p.model != row.model {
						before = oracle_str_lt(p.model, row.model)
					} else if !oracle_opt_eq(p.directory, row.directory) {
						before = oracle_opt_lt(p.directory, row.directory)
					} else {
						before = oracle_opt_lt(p.effort, row.effort)
					}
				}
				testing.expectf(t, before, "seed %d: session rows %d not strictly sorted", seed, i)
			}
			matched := false
			for g in sgroups {
				if g.bucket == row.timestamp.secs && g.agent == row.agent && g.model == row.model && oracle_opt_eq(g.dir, row.directory) && oracle_opt_eq(g.effort, row.effort) {
					matched = true
					testing.expect_value(t, dec_micros(row.cost), i128(g.micros))
					testing.expect_value(t, row.input_tokens, g.tok[0])
					testing.expect_value(t, row.output_tokens, g.tok[1])
					testing.expect_value(t, row.cache_creation_tokens, g.tok[2])
					testing.expect_value(t, row.cache_read_tokens, g.tok[3])
					testing.expect_value(t, row.total_tokens, g.tok[0] + g.tok[1] + g.tok[2] + g.tok[3])
				}
			}
			testing.expectf(t, matched, "seed %d: session row %d has no oracle group", seed, i)
		}
		total_d: i128
		prev_day := -1
		for row, i in agg.daily {
			total_d += dec_micros(row.cost)
			testing.expect_value(t, row.machine, LOCAL_MACHINE)
			testing.expect(t, !row.directory.present && !row.effort.present, "daily rows carry no directory or effort")
			di := -1
			for k in 0 ..< len(c.days) {
				if oracle_date_eq(c.days[k].date, row.date) {
					di = k
				}
			}
			testing.expectf(t, di >= 0, "seed %d: daily date outside the table", seed)
			if i > 0 {
				p := agg.daily[i - 1]
				before := prev_day < di
				if prev_day == di {
					before = p.agent != row.agent && oracle_str_lt(p.agent, row.agent)
					if p.agent == row.agent {
						before = oracle_str_lt(p.model, row.model)
					}
				}
				testing.expectf(t, before, "seed %d: daily rows %d not strictly sorted", seed, i)
			}
			prev_day = di
			matched := false
			for g in dgroups {
				if g.day == di && g.agent == row.agent && g.model == row.model {
					matched = true
					testing.expect_value(t, dec_micros(row.cost), i128(g.micros))
					testing.expect_value(t, row.input_tokens, g.tok[0])
					testing.expect_value(t, row.output_tokens, g.tok[1])
					testing.expect_value(t, row.cache_creation_tokens, g.tok[2])
					testing.expect_value(t, row.cache_read_tokens, g.tok[3])
					testing.expect_value(t, row.total_tokens, g.tok[0] + g.tok[1] + g.tok[2] + g.tok[3])
				}
			}
			testing.expectf(t, matched, "seed %d: daily row %d has no oracle group", seed, i)
		}
		// Conservation: each projection sums to the input.
		want: i128
		for m in kept_micros {
			want += i128(m)
		}
		testing.expect_value(t, total_s, want)
		testing.expect_value(t, total_d, want)

		aggregation_destroy(&agg)
		delete(kept)
		delete(kept_micros)
		delete(sgroups)
		delete(dgroups)
		case_destroy(&c)
	}
}
