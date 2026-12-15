// Bounded model of one local-day partition of the usage-windows package.
//
// Scope (see implementation.md, "Model correspondence"): one UTC day
// [0, 86400) with one agent and one model, a flat directory filter, cached
// session rows and raw rows, and the half-open interval rules of
// exact_event_cost, selected_period_cost (the "today" rules, with and without
// a live watermark), the 15-minute bucket floor including i64 underflow
// (fault 6), and the production source selector (`Choose`, replayed against
// choose_source) whose interior and legacy inputs stand for the retention and
// legacy-completeness decisions. Computing those decisions from dates and
// rows, daily rows, legacy cost allocation, aggregate_events grouping and
// exact decimal arithmetic are NOT in this model; they are covered by Lean
// (abstract conservation and kernel correspondence) and by the differential
// oracle (oracle_test.odin, dashboard_daily_test.odin).
//
// Encodings (bijective, documented in the replay driver):
//   t  seconds since the day start, 0 <= t < 86400
//   c  cost in cents (Odin Decimal with scale 2), 0 <= c
//   d  directory id: 0 = absent, 1 = "dir-1", 2 = "dir-2"
//   dirs  the directory selector set; ids are 1 or 2, never 0
//   fault  the Odin Error ordinal: 0 None, 8 MissingBoundary, 11 InvalidWatermark
//
// `last` records the action that produced each state so a typed driver can
// decode it from the trace. Invariants are stated from the intended
// behaviour, using different decompositions than the transitions: split
// additivity for exact scans, clamped complementary windows for the
// watermark, and the floor characterisation for buckets.
module usage_windows {
  type Row = { t: int, c: int, d: int }

  type Action =
    | Init
    | AddRaw({ t: int, c: int, d: int })
    | AddSession({ t: int, c: int, d: int })
    | Exact({ lo: int, hi: int, dirs: Set[int] })
    | Today({ lo: int, hi: int, wm: int, has_wm: bool, dirs: Set[int] })
    | Bucket(int)
    | Choose({ is_today: bool, interior: bool, has_wm: bool, legacy: bool,
               has_raw: bool, has_sess: bool })

  val I64_MIN = -9223372036854775807 - 1
  val DAY = 86400
  val QUARTER = 900
  val MAX_STEPS = 8
  val MAX_ROWS = 3

  var raw: List[Row]
  var sessions: List[Row]
  var prev_raw: List[Row]
  var prev_sessions: List[Row]
  var result: int
  var fault: int
  var steps: int
  var last: Action

  // ------------------------------------------------------------ definitions

  pure def inWin(t: int, lo: int, hi: int): bool = lo <= t and t < hi

  // Empty selector set accepts every row including an absent directory;
  // otherwise the row needs a present directory in the set.
  pure def dirOk(d: int, dirs: Set[int]): bool =
    dirs == Set() or (d != 0 and dirs.contains(d))

  pure def total(rows: List[Row], pred: (Row) => bool): int =
    rows.foldl(0, (acc, r) => if (pred(r)) acc + r.c else acc)

  pure def exactOf(rows: List[Row], lo: int, hi: int, dirs: Set[int]): int =
    total(rows, r => inWin(r.t, lo, hi) and dirOk(r.d, dirs))

  // The error an invalid "today" query reports, in the order the package
  // checks: an empty or reversed window answers zero before any lookup, then
  // the watermark is validated, then day coverage.
  pure def todayFault(lo: int, hi: int, wm: int, has_wm: bool): int =
    if (lo >= hi) 0
    else if (has_wm and (wm < 0 or wm > DAY or wm % QUARTER != 0)) 11
    else if (lo < 0 or hi > DAY) 8
    else 0

  // Source rule for today's single partition.
  pure def todayOf(rs: List[Row], ss: List[Row], lo: int, hi: int,
                   wm: int, has_wm: bool, dirs: Set[int]): int =
    if (has_wm)
      total(ss, r => r.t < wm and inWin(r.t, lo, hi) and dirOk(r.d, dirs))
        + total(rs, r => r.t >= wm and inWin(r.t, lo, hi) and dirOk(r.d, dirs))
    else if (rs.length() == 0 and ss.length() > 0)
      exactOf(ss, lo, hi, dirs)
    else
      exactOf(rs, lo, hi, dirs)

  // Floor toward negative infinity to a multiple of the quarter hour, over
  // unbounded integers.
  pure def floorQ(t: int): int =
    t - (if (t % QUARTER < 0) t % QUARTER + QUARTER else t % QUARTER)

  // Source ordinal chosen for one partition, numbered like the production
  // Source enum: 0 Interior, 1 TodayWatermark, 2 TodaySessions, 3 TodayRaw,
  // 4 HistoricalRaw, 5 HistoricalSessions, 6 Legacy. First applicable rule
  // wins: interior (retention) shortcut, then today rules, then legacy, then
  // historical raw over cached sessions. The retention interior test and the
  // legacy completeness decision are inputs here; computing them from dates
  // and rows is covered by the differential oracle, not by this model.
  pure def sourceOf(is_today: bool, interior: bool, has_wm: bool, legacy: bool,
                    has_raw: bool, has_sess: bool): int =
    if (interior) 0
    else if (is_today and has_wm) 1
    else if (is_today and not(has_raw) and has_sess) 2
    else if (is_today) 3
    else if (legacy) 6
    else if (not(has_wm) and has_raw) 4
    else 5

  // --------------------------------------------------------------- actions

  action init = all {
    raw' = [],
    sessions' = [],
    prev_raw' = [],
    prev_sessions' = [],
    result' = 0,
    fault' = 0,
    steps' = 0,
    last' = Init,
  }

  action add_raw(t: int, c: int, d: int): bool = all {
    steps < MAX_STEPS,
    raw.length() < MAX_ROWS,
    t >= 0,
    t < DAY,
    raw' = raw.append({ t: t, c: c, d: d }),
    sessions' = sessions,
    prev_raw' = raw,
    prev_sessions' = sessions,
    result' = 0,
    fault' = 0,
    steps' = steps + 1,
    last' = AddRaw({ t: t, c: c, d: d }),
  }

  action add_session(t: int, c: int, d: int): bool = all {
    steps < MAX_STEPS,
    sessions.length() < MAX_ROWS,
    t >= 0,
    t < DAY,
    raw' = raw,
    sessions' = sessions.append({ t: t, c: c, d: d }),
    prev_raw' = raw,
    prev_sessions' = sessions,
    result' = 0,
    fault' = 0,
    steps' = steps + 1,
    last' = AddSession({ t: t, c: c, d: d }),
  }

  action exact(lo: int, hi: int, dirs: Set[int]): bool = all {
    steps < MAX_STEPS,
    raw' = raw,
    sessions' = sessions,
    prev_raw' = raw,
    prev_sessions' = sessions,
    result' = exactOf(raw, lo, hi, dirs),
    fault' = 0,
    steps' = steps + 1,
    last' = Exact({ lo: lo, hi: hi, dirs: dirs }),
  }

  action today(lo: int, hi: int, wm: int, has_wm: bool, dirs: Set[int]): bool = {
    val code = todayFault(lo, hi, wm, has_wm)
    all {
      steps < MAX_STEPS,
      raw' = raw,
      sessions' = sessions,
      prev_raw' = raw,
      prev_sessions' = sessions,
      fault' = code,
      result' = if (code != 0) 0 else todayOf(raw, sessions, lo, hi, wm, has_wm, dirs),
      steps' = steps + 1,
      last' = Today({ lo: lo, hi: hi, wm: wm, has_wm: has_wm, dirs: dirs }),
    }
  }

  action bucket(t: int): bool = all {
    steps < MAX_STEPS,
    raw' = raw,
    sessions' = sessions,
    prev_raw' = raw,
    prev_sessions' = sessions,
    // Floor toward negative infinity for negative instants (-1 -> -900). A
    // floor below the i64 minimum is InvalidBucket (6) with no result.
    result' = if (floorQ(t) < I64_MIN) 0 else floorQ(t),
    fault' = if (floorQ(t) < I64_MIN) 6 else 0,
    steps' = steps + 1,
    last' = Bucket(t),
  }

  action choose(is_today: bool, interior: bool, has_wm: bool, legacy: bool,
                has_raw: bool, has_sess: bool): bool = all {
    steps < MAX_STEPS,
    raw' = raw,
    sessions' = sessions,
    prev_raw' = raw,
    prev_sessions' = sessions,
    result' = sourceOf(is_today, interior, has_wm, legacy, has_raw, has_sess),
    fault' = 0,
    steps' = steps + 1,
    last' = Choose({ is_today: is_today, interior: interior, has_wm: has_wm,
                     legacy: legacy, has_raw: has_raw, has_sess: has_sess }),
  }

  action step = {
    nondet t = Set(0, 899, 900, 28799, 28800, 28801, 86399).oneOf()
    nondet bt = Set(-901, -900, -1, 0, 1, 899, 900, 86399).oneOf()
    nondet c = Set(0, 1, 2, 5, 40).oneOf()
    nondet d = Set(0, 1, 2).oneOf()
    nondet lo = Set(-900, 0, 28800, 28801).oneOf()
    nondet hi = Set(0, 28800, 28801, 86400, 87300).oneOf()
    nondet wm = Set(-900, 0, 900, 28800, 28801, 86400, 87300).oneOf()
    nondet has_wm = Set(true, false).oneOf()
    nondet dirs = Set(Set(), Set(1), Set(2), Set(1, 2)).oneOf()
    nondet b1 = Set(true, false).oneOf()
    nondet b2 = Set(true, false).oneOf()
    nondet b3 = Set(true, false).oneOf()
    nondet b4 = Set(true, false).oneOf()
    nondet b5 = Set(true, false).oneOf()
    any {
      add_raw(t, c, d),
      add_session(t, c, d),
      exact(lo, hi, dirs),
      today(lo, hi, wm, has_wm, dirs),
      bucket(bt),
      choose(b1, b2, has_wm, b3, b4, b5),
    }
  }

  // ------------------------------------------------------------ invariants

  val rows_valid = and {
    raw.length() <= MAX_ROWS,
    sessions.length() <= MAX_ROWS,
    raw.indices().forall(i =>
      raw[i].t >= 0 and raw[i].t < DAY and raw[i].c >= 0 and raw[i].d >= 0 and raw[i].d <= 2),
    sessions.indices().forall(i =>
      sessions[i].t >= 0 and sessions[i].t < DAY and sessions[i].c >= 0
        and sessions[i].d >= 0 and sessions[i].d <= 2),
    steps >= 0 and steps <= MAX_STEPS,
  }

  // Safe domain: costs are small, so no sum can exceed the sum of all rows.
  val no_overflow = {
    val all_cost = total(raw, r => true) + total(sessions, r => true)
    val is_bucket = match last { | Bucket(_) => true | _ => false }
    and { result >= 0 or is_bucket, result <= all_cost + DAY }
  }

  // Each operation's effect on the stored rows, stated from the contract.
  val effect_ok = match last {
    | Init => and {
        raw == [], sessions == [], prev_raw == [], prev_sessions == [],
        result == 0, fault == 0, steps == 0,
      }
    | AddRaw(r) => and {
        raw == prev_raw.append(r), sessions == prev_sessions, result == 0, fault == 0,
      }
    | AddSession(r) => and {
        raw == prev_raw, sessions == prev_sessions.append(r), result == 0, fault == 0,
      }
    | Exact(a) => and {
        raw == prev_raw, sessions == prev_sessions, fault == 0, result >= 0,
        // Split additivity at every interesting midpoint inside the window.
        Set(0, 900, 28800, 28801, 86400).filter(m => a.lo <= m and m <= a.hi).forall(m =>
          result == exactOf(raw, a.lo, m, a.dirs) + exactOf(raw, m, a.hi, a.dirs)),
        // A reversed or empty window selects nothing.
        a.lo >= a.hi implies result == 0,
        // Narrowing the filter never increases the cost.
        result <= exactOf(raw, a.lo, a.hi, Set()),
      }
    | Today(a) => and {
        raw == prev_raw, sessions == prev_sessions,
        or { fault == 0, fault == 8, fault == 11 },
        // Failure atomicity: an error leaves no usable partial cost.
        fault != 0 implies result == 0,
        a.lo >= a.hi implies (fault == 0 and result == 0),
        // Watermark coverage by clamped complementary windows: cached sessions
        // answer [lo, min(hi, w)) and raw events answer [max(lo, w), hi); the two
        // are disjoint and together cover the window.
        (a.has_wm and fault == 0 and a.lo < a.hi) implies (
          result ==
            exactOf(sessions, a.lo, if (a.hi < a.wm) a.hi else a.wm, a.dirs)
              + exactOf(raw, if (a.lo > a.wm) a.lo else a.wm, a.hi, a.dirs)),
        // Without a watermark exactly one source answers the whole window.
        (not(a.has_wm) and fault == 0) implies (
          result == (if (raw.length() == 0 and sessions.length() > 0)
                       exactOf(sessions, a.lo, a.hi, a.dirs)
                     else exactOf(raw, a.lo, a.hi, a.dirs))),
        // Day coverage failures are exactly the windows leaving the day.
        // Exact fault classification, stated independently of todayFault: an
        // unaligned or out-of-day watermark is checked first, then coverage.
        (fault == 11) iff (a.lo < a.hi and a.has_wm
                           and (a.wm < 0 or a.wm > DAY or a.wm % QUARTER != 0)),
        (fault == 8) iff (a.lo < a.hi and (a.lo < 0 or a.hi > DAY)
                          and not(a.has_wm and (a.wm < 0 or a.wm > DAY or a.wm % QUARTER != 0))),
      }
    | Bucket(t) => and {
        raw == prev_raw, sessions == prev_sessions,
        or { fault == 0, fault == 6 },
        // Floor characterisation: a multiple of 900 in (t - 900, t] that is
        // representable as an i64 second count.
        (fault == 0) implies (and {
          result <= t, t < result + QUARTER, result % QUARTER == 0, result >= I64_MIN,
        }),
        // Underflow is only possible within one bucket of the i64 minimum and
        // leaves no partial result.
        (fault == 6) implies (result == 0 and t < I64_MIN + QUARTER),
      }
    | Choose(a) => and {
        raw == prev_raw, sessions == prev_sessions, fault == 0,
        result >= 0, result <= 6,
        // Retention interior shortcut beats every other rule.
        a.interior implies result == 0,
        // Today never selects a historical or legacy source; the watermark
        // rule applies exactly to non-interior today partitions with one.
        (a.is_today and not(a.interior)) implies (result >= 1 and result <= 3),
        (result == 1) iff (a.is_today and not(a.interior) and a.has_wm),
        (result == 2) iff (a.is_today and not(a.interior) and not(a.has_wm)
                           and not(a.has_raw) and a.has_sess),
        // Historical partitions: legacy overrides cached sessions and raw.
        (not(a.is_today) and not(a.interior)) implies (result >= 4),
        (result == 6) iff (not(a.is_today) and not(a.interior) and a.legacy),
        (result == 4) iff (not(a.is_today) and not(a.interior) and not(a.legacy)
                           and not(a.has_wm) and a.has_raw),
      }
  }

  val safe = and { rows_valid, no_overflow, effect_ok }

  // ---------------------------------------------- reachability witnesses
  // Each witness is a deliberately violated invariant: `quint run` with
  // `--invariant w_...` must report a violation, proving the scenario is
  // reachable and the safe invariant is not vacuous.

  val w_exact_positive = match last { | Exact(_) => result == 0 | _ => true }
  val w_watermark_cost = match last {
    | Today(a) => not(a.has_wm and fault == 0 and result > 0)
    | _ => true
  }
  val w_preseed = match last {
    | Today(a) => not(not(a.has_wm) and fault == 0 and result > 0
                      and raw.length() == 0 and sessions.length() > 0)
    | _ => true
  }
  val w_bad_watermark = match last { | Today(_) => fault != 11 | _ => true }
  val w_missing_boundary = match last { | Today(_) => fault != 8 | _ => true }
  val w_row_at_watermark = match last {
    | Today(a) => not(a.has_wm and fault == 0 and a.lo <= a.wm and a.wm < a.hi
                      and raw.indices().exists(i => raw[i].t == a.wm and raw[i].c > 0))
    | _ => true
  }
  val w_bucket_rounds_down = match last { | Bucket(t) => result == t | _ => true }
  val w_filtered = match last {
    | Exact(a) => not(a.dirs != Set() and result > 0)
    | _ => true
  }

  val w_legacy_source = match last { | Choose(_) => result != 6 | _ => true }
  val w_interior_source = match last { | Choose(_) => result != 0 | _ => true }

  // ------------------------------------------------------ directed traces
  // Run with `quint test`. Each is a concrete scenario from the design.

  run watermarkEqualityRun = {
    init
      .then(add_session(28700, 40, 1))     // cached, before w = 08:00
      .then(add_raw(28800, 15, 1))         // exactly at w: live range
      .then(add_raw(28799, 15, 1))         // one second before w: duplicate, ignored
      .then(today(0, DAY, 28800, true, Set()))
      .expect(result == 55 and fault == 0)
  }

  run preseedRun = {
    init
      .then(add_session(100, 40, 0))
      .then(today(0, DAY, 0, false, Set()))
      .expect(result == 40 and fault == 0)
  }

  run rawWinsWithoutWatermarkRun = {
    init
      .then(add_session(100, 40, 0))
      .then(add_raw(200, 7, 0))
      .then(today(0, DAY, 0, false, Set()))
      .expect(result == 7 and fault == 0)
  }

  run invalidWatermarkRun = {
    init
      .then(add_raw(200, 7, 0))
      .then(today(0, DAY, 28801, true, Set()))
      .expect(result == 0 and fault == 11)
  }

  run missingBoundaryRun = {
    init
      .then(today(-900, 28800, 0, false, Set()))
      .expect(result == 0 and fault == 8)
  }

  run emptyWindowBeforeLookupRun = {
    init
      .then(today(86400, 87300, 28801, true, Set()))   // lo < hi and out of day: still a fault
      .then(today(28800, 28800, 28801, true, Set()))   // empty window: zero, no validation
      .expect(result == 0 and fault == 0)
  }

  // Floor toward negative infinity: -1 -> -900, -900 stays, -901 -> -1800.
  // The i64 underflow fault of the scalar kernel is outside this unbounded
  // integer model; directed Odin tests and the Lean contract cover it.
  run bucketNegativeFloorRun = {
    init
      .then(bucket(-1))
      .expect(result == -900)
      .then(bucket(-900))
      .expect(result == -900)
      .then(bucket(-901))
      .expect(result == -1800)
  }

  // Legacy fallback: a complete-partition legacy decision wins over cached
  // sessions and raw rows on historical days, but never over today or the
  // retention interior shortcut.
  run legacyFallbackRun = {
    init
      .then(choose(false, false, false, true, true, true))    // legacy beats raw
      .expect(result == 6 and fault == 0)
      .then(choose(false, false, true, true, false, true))    // and sessions
      .expect(result == 6)
      .then(choose(true, false, false, true, true, true))     // today ignores legacy
      .expect(result == 3)
      .then(choose(false, false, false, false, false, true))  // no legacy: sessions
      .expect(result == 5)
      .then(choose(false, false, false, false, true, true))   // no legacy: raw
      .expect(result == 4)
      .then(choose(false, false, true, false, true, true))    // watermark suppresses raw
      .expect(result == 5)
  }

  // Retention interior shortcut: cached daily totals win regardless of today,
  // watermark, legacy and row availability. Today rules follow otherwise.
  run retentionInteriorRun = {
    init
      .then(choose(false, true, false, true, true, true))
      .expect(result == 0)
      .then(choose(true, true, true, true, true, true))
      .expect(result == 0)
      .then(choose(true, false, true, false, false, false))   // today with watermark
      .expect(result == 1)
      .then(choose(true, false, false, false, false, true))   // preseed
      .expect(result == 2)
      .then(choose(true, false, false, false, true, true))    // raw wins
      .expect(result == 3)
  }

  // Overflow: the floor of the i64 minimum leaves the representable range,
  // while the maximum and the first fitting bucket do not.
  run bucketOverflowRun = {
    init
      .then(bucket(I64_MIN))
      .expect(result == 0 and fault == 6)
      .then(bucket(9223372036854775807))
      .expect(fault == 0 and result % QUARTER == 0 and result <= 9223372036854775807)
      .then(bucket(-1))
      .expect(result == -900 and fault == 0)
  }

  run bucketFloorRun = {
    init
      .then(bucket(899))
      .expect(result == 0)
      .then(bucket(900))
      .expect(result == 900)
      .then(bucket(901))
      .expect(result == 900)
  }
}
