-- Correspondence proofs for the extracted production kernel.
--
-- This file is appended to the extracted `Kernel.lean` in the run directory (extracted by
-- `raven ir extract-lean odin/usage_windows/scalar.odin`) by tools/verify.py
-- and checked with `bin/raven lean prove`. Every theorem below is about
-- `UsageWindows.<proc>` as extracted from the shipped Odin source, and each
-- specification is written independently of that source (flat integer
-- arithmetic, divisibility, truth tables), so a change to the Odin kernel
-- that breaks the contract fails here. The same file is checked against a
-- boundary mutant (`t_nanos >= start_nanos` -> `>`), which must NOT prove.
--
-- No `sorry`, no new axioms.

namespace UsageWindows

/-- Flat nanosecond coordinate of a (seconds, nanoseconds) instant. -/
def flatNs (s : Int64) (n : UInt32) : Int := s.toInt * 1000000000 + (n.toNat : Int)

theorem i64_bounds (x : Int64) :
    -9223372036854775808 ≤ x.toInt ∧ x.toInt ≤ 9223372036854775807 := by
  first
    | exact ⟨Int64.le_toInt x, Int64.toInt_le x⟩
    | exact ⟨Int64.toInt_minValue ▸ Int64.minValue_le_toInt x, Int64.toInt_le x⟩
    | (constructor <;> simp [Int64.toInt] <;> omega)

/-! ### in_half_open: start <= t < end on valid instants -/

theorem in_half_open_spec (ts ss es : Int64) (tn sn en : UInt32)
    (ht : tn.toNat < 1000000000) (hs : sn.toNat < 1000000000) (he : en.toNat < 1000000000) :
    in_half_open ts tn ss sn es en = true ↔
      (flatNs ss sn ≤ flatNs ts tn ∧ flatNs ts tn < flatNs es en) := by
  unfold in_half_open flatNs
  simp only [Id.run, pure, Bool.and_eq_true, Bool.or_eq_true, decide_eq_true_eq]
  simp only [Int64.lt_iff_toInt_lt, UInt32.lt_iff_toNat_lt, ← Int64.toInt_inj, gt_iff_lt]
  try rw [ge_iff_le, UInt32.le_iff_toNat_le]
  omega

/-- The inclusive lower bound: a nonempty interval contains its start. -/
theorem in_half_open_includes_start (ss es : Int64) (sn en : UInt32)
    (hs : sn.toNat < 1000000000) (he : en.toNat < 1000000000)
    (hlt : flatNs ss sn < flatNs es en) :
    in_half_open ss sn ss sn es en = true := by
  rw [in_half_open_spec ss ss es sn sn en hs hs he]
  exact ⟨Int.le_refl _, hlt⟩

/-- The exclusive upper bound: the end instant is never inside. -/
theorem in_half_open_excludes_end (ss es : Int64) (sn en : UInt32)
    (hs : sn.toNat < 1000000000) (he : en.toNat < 1000000000) :
    in_half_open es en ss sn es en = false := by
  have h := in_half_open_spec es ss es en sn en he hs he
  cases hb : in_half_open es en ss sn es en
  · rfl
  · rw [hb] at h
    have := (h.mp rfl).2
    exact absurd this (Int.lt_irrefl _)

/-! ### cached_part: split of [start, end) into [start, w) and [w, end) -/

theorem cached_part_spec (ts ss ws : Int64) (tn sn wn : UInt32)
    (ht : tn.toNat < 1000000000) (hs : sn.toNat < 1000000000) (hw : wn.toNat < 1000000000) :
    cached_part ts tn ss sn ws wn = true ↔
      (flatNs ss sn ≤ flatNs ts tn ∧ flatNs ts tn < flatNs ws wn) := by
  unfold cached_part
  exact in_half_open_spec ts ss ws tn sn wn ht hs hw

/-- Cached and live parts are disjoint and cover [start, end) when start <= w <= end. -/
theorem cached_live_partition (ts ss ws es : Int64) (tn sn wn en : UInt32)
    (ht : tn.toNat < 1000000000) (hs : sn.toNat < 1000000000)
    (hw : wn.toNat < 1000000000) (he : en.toNat < 1000000000)
    (h1 : flatNs ss sn ≤ flatNs ws wn) (h2 : flatNs ws wn ≤ flatNs es en) :
    in_half_open ts tn ss sn es en = true ↔
      (cached_part ts tn ss sn ws wn = true ∨ in_half_open ts tn ws wn es en = true) := by
  rw [in_half_open_spec ts ss es tn sn en ht hs he, cached_part_spec ts ss ws tn sn wn ht hs hw,
    in_half_open_spec ts ws es tn wn en ht hw he]
  omega

theorem cached_live_disjoint (ts ss ws es : Int64) (tn sn wn en : UInt32)
    (ht : tn.toNat < 1000000000) (hs : sn.toNat < 1000000000)
    (hw : wn.toNat < 1000000000) (he : en.toNat < 1000000000) :
    ¬ (cached_part ts tn ss sn ws wn = true ∧ in_half_open ts tn ws wn es en = true) := by
  rw [cached_part_spec ts ss ws tn sn wn ht hs hw, in_half_open_spec ts ws es tn wn en ht hw he]
  omega

/-! ### choose_source: priority order, all 64 boolean combinations -/

theorem choose_source_interior (a c d e f : Bool) :
    choose_source a true c d e f = Source.Interior := by
  cases a <;> cases c <;> cases d <;> cases e <;> cases f <;> rfl

theorem choose_source_today_watermark (d e f : Bool) :
    choose_source true false true d e f = Source.TodayWatermark := by
  cases d <;> cases e <;> cases f <;> rfl

theorem choose_source_today_sessions (d : Bool) :
    choose_source true false false d false true = Source.TodaySessions := by
  cases d <;> rfl

theorem choose_source_today_raw (d e f : Bool) (h : ¬ (e = false ∧ f = true)) :
    choose_source true false false d e f = Source.TodayRaw := by
  cases d <;> cases e <;> cases f <;> simp_all <;> rfl

theorem choose_source_legacy (c e f : Bool) :
    choose_source false false c true e f = Source.Legacy := by
  cases c <;> cases e <;> cases f <;> rfl

theorem choose_source_historical_raw (f : Bool) :
    choose_source false false false false true f = Source.HistoricalRaw := by
  cases f <;> rfl

theorem choose_source_historical_sessions (c e f : Bool) (h : c = true ∨ e = false) :
    choose_source false false c false e f = Source.HistoricalSessions := by
  cases c <;> cases e <;> cases f <;> simp_all <;> rfl

/-- Totality and range: every input maps to a defined source with a stable code. -/
theorem choose_source_total (a b c d e f : Bool) :
    (choose_source a b c d e f).value ≤ 6 ∧ 0 ≤ (choose_source a b c d e f).value := by
  generalize choose_source a b c d e f = source
  cases source <;> decide

theorem tmod_facts (a b : Int) (hb : 0 < b) :
    (0 ≤ a → 0 ≤ Int.tmod a b ∧ Int.tmod a b < b) ∧
    (a < 0 → -b < Int.tmod a b ∧ Int.tmod a b ≤ 0) ∧
    ∃ q : Int, a = b * q + Int.tmod a b := by
  refine ⟨fun ha => ⟨Int.tmod_nonneg b ha, Int.tmod_lt_of_pos a hb⟩, ?_,
    ⟨a.tdiv b, (Int.mul_tdiv_add_tmod a b).symm⟩⟩
  intro ha
  have lo := Int.tmod_nonneg b (show 0 ≤ -a by omega)
  have hi := Int.tmod_lt_of_pos (-a) hb
  rw [Int.neg_tmod] at lo hi
  omega

theorem floor_remainder_spec (secs width : Int64) (hw : 0 < width.toInt) :
    ∃ r : Int64, floor_remainder secs width = some r ∧
      0 ≤ r.toInt ∧ r.toInt < width.toInt ∧
      ∃ q : Int, secs.toInt = width.toInt * q + r.toInt := by
  have hb : width ≠ 0 := by
    intro e
    rw [e] at hw
    simp at hw
  have hmin := i64_bounds secs
  have hmax := i64_bounds width
  have hnot : ¬ (secs.toInt = -9223372036854775808 ∧ width.toInt = -1) := by omega
  have hrem : raven_rem_i64 secs width =
      some (raven_ofint_i64 (Int.tmod secs.toInt width.toInt)) := by
    unfold raven_rem_i64
    simp [hb, hnot]
  obtain ⟨hnn, hneg, ⟨q, hq⟩⟩ := tmod_facts secs.toInt width.toInt hw
  -- the truncated remainder is within (-width, width) so it fits in Int64
  have hlo : -9223372036854775808 ≤ Int.tmod secs.toInt width.toInt := by
    by_cases hs : 0 ≤ secs.toInt
    · have := (hnn hs).1; omega
    · have := (hneg (by omega)).1; omega
  have hhi : Int.tmod secs.toInt width.toInt ≤ 9223372036854775807 := by
    by_cases hs : 0 ≤ secs.toInt
    · have := (hnn hs).2; omega
    · have := (hneg (by omega)).2; omega
  have hcast : (raven_ofint_i64 (Int.tmod secs.toInt width.toInt)).toInt =
      Int.tmod secs.toInt width.toInt := by
    unfold raven_ofint_i64
    exact Int64.toInt_ofInt_of_le hlo (by omega)
  have hzero : (0 : Int64).toInt = 0 := by first | simp | rfl | decide
  by_cases ht : Int.tmod secs.toInt width.toInt < 0
  · -- negative truncated remainder: floor_remainder adds width
    have hs : secs.toInt < 0 := by
      apply Classical.byContradiction
      intro hs'
      have := (hnn (by omega)).1
      omega
    have hb2 := hneg hs
    have hl : raven_ofint_i64 (Int.tmod secs.toInt width.toInt) < 0 := by
      rw [Int64.lt_iff_toInt_lt, hcast, hzero]
      exact ht
    have hsum : (raven_ofint_i64 (Int.tmod secs.toInt width.toInt) + width).toInt =
        Int.tmod secs.toInt width.toInt + width.toInt := by
      rw [Int64.toInt_add, hcast]
      apply Int.bmod_eq_of_le <;> omega
    refine ⟨raven_ofint_i64 (Int.tmod secs.toInt width.toInt) + width, ?_, ?_, ?_, ?_⟩
    · unfold floor_remainder
      simp [hrem, hl]
    · rw [hsum]; omega
    · rw [hsum]; omega
    · exact ⟨q - 1, by rw [hsum]; rw [Int.mul_sub, Int.mul_one]; omega⟩
  · have hnl : ¬ (raven_ofint_i64 (Int.tmod secs.toInt width.toInt) < 0) := by
      rw [Int64.lt_iff_toInt_lt, hcast, hzero]
      exact ht
    have hrange : 0 ≤ Int.tmod secs.toInt width.toInt ∧ Int.tmod secs.toInt width.toInt < width.toInt := by
      by_cases hs : 0 ≤ secs.toInt
      · exact hnn hs
      · have := hneg (by omega)
        omega
    refine ⟨raven_ofint_i64 (Int.tmod secs.toInt width.toInt), ?_, ?_, ?_, ?_⟩
    · unfold floor_remainder
      simp [hrem, hnl]
    · rw [hcast]; exact hrange.1
    · rw [hcast]; exact hrange.2
    · exact ⟨q, by rw [hcast]; omega⟩

theorem floor_remainder_no_fault_of_pos (secs width : Int64) (hw : 0 < width.toInt) :
    floor_remainder_no_fault secs width := by
  obtain ⟨r, hr, -⟩ := floor_remainder_spec secs width hw
  unfold floor_remainder_no_fault
  rw [hr]
  rfl

/-! ### floor_multiple: secs - remainder, guarded by floor_multiple_fits -/

theorem floor_multiple_spec (secs width : Int64) (hw : 0 < width.toInt)
    (hfit : floor_multiple_fits secs width = some true) :
    ∃ m : Int64, floor_multiple secs width = some m ∧
      ∃ q : Int, secs.toInt = width.toInt * q + (secs.toInt - m.toInt) ∧
        0 ≤ secs.toInt - m.toInt ∧ secs.toInt - m.toInt < width.toInt := by
  obtain ⟨r, hr, h0, h1, q, hq⟩ := floor_remainder_spec secs width hw
  have hmin := i64_bounds secs
  have hmax := i64_bounds width
  have hge : -9223372036854775808 ≤ secs.toInt - r.toInt := by
    unfold floor_multiple_fits at hfit
    rw [hr] at hfit
    change some (decide (secs ≥ (-9223372036854775808 : Int64) + r)) = some true at hfit
    have h := of_decide_eq_true (Option.some.inj hfit)
    have hminval : (-9223372036854775808 : Int64).toInt = -9223372036854775808 := by decide
    rw [ge_iff_le, Int64.le_iff_toInt_le, Int64.toInt_add, hminval,
        Int.bmod_eq_of_le (by omega) (by omega)] at h
    omega
  have hle : secs.toInt - r.toInt ≤ 9223372036854775807 := by omega
  have hm : floor_multiple secs width = some (secs - r) := by
    simp [floor_multiple, hr, raven_sub_i64, hge, hle]
  have hmt : (secs - r).toInt = secs.toInt - r.toInt := by
    rw [Int64.toInt_sub]
    apply Int.bmod_eq_of_le <;> omega
  exact ⟨secs - r, hm, q, by rw [hmt]; omega, by rw [hmt]; omega, by rw [hmt]; omega⟩

theorem floor_multiple_no_fault_of_fits (secs width : Int64) (hw : 0 < width.toInt)
    (hfit : floor_multiple_fits secs width = some true) :
    floor_multiple_no_fault secs width := by
  obtain ⟨m, hm, -⟩ := floor_multiple_spec secs width hw hfit
  unfold floor_multiple_no_fault
  rw [hm]
  rfl

/-- The guard is also complete: a floored value that is representable passes it. -/
theorem floor_multiple_fits_some (secs width : Int64) (hw : 0 < width.toInt) :
    (floor_multiple_fits secs width).isSome = true := by
  obtain ⟨r, hr, -⟩ := floor_remainder_spec secs width hw
  unfold floor_multiple_fits
  rw [hr]
  rfl

/-- Representability converse: whenever the floored value is representable the
guard accepts it. With `floor_multiple_spec` (guard true implies the value
`secs - r` is returned and representable) this makes the guard succeed
exactly when `secs - r` fits in `Int64`. -/
theorem floor_multiple_fits_of_representable (secs width : Int64) (hw : 0 < width.toInt)
    (hrep : ∀ r : Int64, floor_remainder secs width = some r →
      -9223372036854775808 ≤ secs.toInt - r.toInt) :
    floor_multiple_fits secs width = some true := by
  obtain ⟨r, hr, h0, h1, -⟩ := floor_remainder_spec secs width hw
  have hmax := i64_bounds width
  have hminval : (-9223372036854775808 : Int64).toInt = -9223372036854775808 := by decide
  have hge : -9223372036854775808 ≤ secs.toInt - r.toInt := hrep r hr
  unfold floor_multiple_fits
  rw [hr]
  have hle : (-9223372036854775808 : Int64) + r ≤ secs := by
    rw [Int64.le_iff_toInt_le, Int64.toInt_add, hminval,
        Int.bmod_eq_of_le (by omega) (by omega)]
    omega
  change some (decide (secs ≥ (-9223372036854775808 : Int64) + r)) = some true
  exact congrArg some (decide_eq_true hle)

/-! ### checked u64 addition and hour conversion -/

theorem token_guard_exact (a b : UInt64) :
    add_u64_fits a b = true ↔ a.toNat + b.toNat < 18446744073709551616 := by
  have hb := b.toNat_lt
  have hm : (18446744073709551615 : UInt64).toNat = 18446744073709551615 := by decide
  simp only [add_u64_fits, Id.run, pure, decide_eq_true_eq, UInt64.le_iff_toNat_le,
    UInt64.toNat_sub, hm]
  omega

theorem add_u64_spec (a b : UInt64) :
    add_u64_fits a b = true ↔ add_u64 a b = some (a + b) := by
  constructor
  · intro h
    simp [add_u64, raven_add_u64, (token_guard_exact a b).mp h]
  · intro h
    have hs : (add_u64 a b).isSome = true := by rw [h]; rfl
    apply Classical.byContradiction
    intro hn
    have : ¬ (a.toNat + b.toNat < 18446744073709551616) := fun hc =>
      hn ((token_guard_exact a b).mpr hc)
    simp [add_u64, raven_add_u64, this] at hs

theorem hours_to_seconds_value (h : UInt32) :
    ∃ s : Int64, hours_to_seconds h = some s ∧ s.toInt = (h.toNat : Int) * 3600 := by
  have bound := h.toNat_lt
  have cast_ok : (Int64.ofInt (h.toNat : Int)).toInt = (h.toNat : Int) := by
    apply Int64.toInt_ofInt_of_le
    all_goals omega
  have t3600 : (3600 : Int64).toInt = 3600 := by decide
  have valid : -9223372036854775808 ≤ (Int64.ofInt (h.toNat : Int)).toInt * (3600 : Int64).toInt ∧
      (Int64.ofInt (h.toNat : Int)).toInt * (3600 : Int64).toInt ≤ 9223372036854775807 := by
    rw [cast_ok, t3600]
    omega
  refine ⟨Int64.ofInt (h.toNat : Int) * 3600, ?_, ?_⟩
  · unfold hours_to_seconds raven_ofint_i64 raven_mul_i64
    rw [ite_eq_left valid]
  · rw [Int64.toInt_mul, cast_ok, t3600]
    apply Int.bmod_eq_of_le <;> omega

/-! ### watermark_aligned: zero nanoseconds on a UTC quarter hour -/

theorem watermark_aligned_spec (secs : Int64) (nanos : UInt32) :
    ∃ b : Bool, watermark_aligned secs nanos = some b ∧
      (b = true ↔ (nanos = 0 ∧ ∃ q : Int, secs.toInt = 900 * q)) := by
  have h900 : (0 : Int) < (900 : Int64).toInt := by decide
  obtain ⟨r, hr, h0, h1, q, hq⟩ := floor_remainder_spec secs 900 h900
  have t900 : (900 : Int64).toInt = 900 := by decide
  rw [t900] at h1 hq
  by_cases hn : nanos = 0
  · have hb : watermark_aligned secs nanos = some (decide (r = 0)) := by
      simp [watermark_aligned, hn, hr]
    refine ⟨decide (r = 0), hb, ?_⟩
    constructor
    · intro h
      have hr0 : r = 0 := of_decide_eq_true h
      refine ⟨hn, q, ?_⟩
      have : r.toInt = 0 := by rw [hr0]; decide
      omega
    · rintro ⟨-, q', hq'⟩
      have hr0 : r.toInt = 0 := by omega
      have : r = 0 := by
        first
          | exact Int64.toInt_inj.mp (by rw [hr0]; decide)
          | exact Int64.eq_of_toInt_eq (by rw [hr0]; decide)
      exact decide_eq_true this
  · have hb : watermark_aligned secs nanos = some false := by
      simp [watermark_aligned, hn]
    refine ⟨false, hb, ?_⟩
    simp [hn]

end UsageWindows
