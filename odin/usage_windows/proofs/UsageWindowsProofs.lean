/-!
Independent contracts for the usage-windows package.

Everything below is stated over mathematical integers, naturals and finite
sums. Nothing here imports or restates the Odin implementation: the theorems
describe what the code is *required* to satisfy.

Scope. These theorems are the abstract contract (I1, I2, I4, I5 of
design.md): half-open interval algebra, flooring, representability of the
checked u64/i64 operations, watermark coverage, source exclusivity and
residual conservation of the legacy allocation. They are not a refinement
proof of the Odin text. The correspondence between this contract and the
extracted kernel (`scalar.odin`, via `raven-ir extract-lean`) is a
separate obligation; see implementation.md, "Proof scope".

Run with `bin/raven-lean prove odin/usage_windows/proofs/UsageWindowsProofs.lean`
(warnings are errors, then the axiom audit: only propext, Classical.choice and
Quot.sound may appear).
-/

namespace UsageWindows

/-! ### I1. Instants and half-open windows -/

/-- An instant: floor seconds and nanoseconds. -/
structure Inst where
  secs : Int
  nanos : Nat

/-- Flat nanosecond value, used only to state the lexicographic order. -/
def Inst.ns (a : Inst) : Int := a.secs * 1000000000 + (a.nanos : Int)

/-- Lexicographic order on (seconds, nanoseconds) is the order of the flat value
whenever both nanosecond fields are below one second. -/
theorem lex_lt_iff_ns_lt (a b : Inst)
    (ha : a.nanos < 1000000000) (hb : b.nanos < 1000000000) :
    (a.secs < b.secs ∨ (a.secs = b.secs ∧ a.nanos < b.nanos)) ↔ a.ns < b.ns := by
  unfold Inst.ns
  constructor <;> intro h <;> omega

/-- Membership in the half-open window [a, b). -/
def inWin (a b t : Int) : Prop := a ≤ t ∧ t < b

theorem inWin_empty (a t : Int) : ¬ inWin a a t := by
  unfold inWin; omega

theorem inWin_reversed (a b t : Int) (h : b ≤ a) : ¬ inWin a b t := by
  unfold inWin; omega

/-- Adjacent windows split a window exactly, with no overlap. -/
theorem inWin_split (a m b t : Int) (h1 : a ≤ m) (h2 : m ≤ b) :
    inWin a b t ↔ inWin a m t ∨ inWin m b t := by
  unfold inWin; omega

theorem inWin_split_disjoint (a m b t : Int) :
    ¬ (inWin a m t ∧ inWin m b t) := by
  unfold inWin; omega

/-- A timestamp in [lo, hi) sits in the day of `lo` through the day of
`hi - 1ns`; equivalently the touched span ends at the day containing the
last included instant. Stated on whole seconds: the last included second of
[lo, hi) is hi - 1 when hi has no fraction. -/
theorem last_included_second (lo hi t : Int) :
    inWin lo hi t → t ≤ hi - 1 := by
  unfold inWin; omega

/-! ### I5. Bucket and hour floors -/

/-- A floor to a multiple of 900 seconds: a multiple of 900 in (s - 900, s]. -/
theorem floor900_spec (s : Int) :
    s / 900 * 900 ≤ s ∧ s < s / 900 * 900 + 900 ∧ (s / 900 * 900) % 900 = 0 := by
  omega

theorem floor3600_spec (s : Int) :
    s / 3600 * 3600 ≤ s ∧ s < s / 3600 * 3600 + 3600 ∧ (s / 3600 * 3600) % 3600 = 0 := by
  omega

theorem floor900_idempotent (s : Int) : (s / 900 * 900) / 900 * 900 = s / 900 * 900 := by
  omega

theorem floor900_monotone (s t : Int) (h : s ≤ t) : s / 900 * 900 ≤ t / 900 * 900 := by
  omega

/-- The floor equals `s - r` where `r` is the non-negative remainder; this is
the form in which the kernel computes it (`floor_multiple`). -/
theorem floor900_eq_sub_rem (s : Int) : s / 900 * 900 = s - s % 900 := by
  omega

/-- The i64 guard: flooring stays representable exactly when `I64_MIN + r ≤ s`. -/
theorem floor900_guard_iff (s : Int) :
    (-9223372036854775808 : Int) ≤ s - s % 900 ↔ (-9223372036854775808 : Int) + s % 900 ≤ s := by
  omega

/-- A floor result is never above the input, so it cannot overflow upwards. -/
theorem floor900_no_overflow_up (s : Int) (h : s ≤ 9223372036854775807) :
    s - s % 900 ≤ 9223372036854775807 := by
  omega

/-- Representable flooring: the checked result exists exactly when it fits. -/
def floorChecked (s : Int) : Option Int :=
  if (-9223372036854775808 : Int) ≤ s - s % 900 then some (s - s % 900) else none

theorem floorChecked_none_iff (s : Int) :
    floorChecked s = none ↔ s - s % 900 < (-9223372036854775808 : Int) := by
  unfold floorChecked
  by_cases h : (-9223372036854775808 : Int) ≤ s - s % 900 <;> simp [h] <;> omega

theorem floorChecked_some (s v : Int) :
    floorChecked s = some v ↔
      ((-9223372036854775808 : Int) ≤ s - s % 900 ∧ v = s - s % 900) := by
  unfold floorChecked
  by_cases h : (-9223372036854775808 : Int) ≤ s - s % 900 <;> simp [h] <;> omega

/-! ### I2. Checked u64 accumulation -/

def U64 : Nat := 18446744073709551616

/-- Checked addition: success exactly when the true sum is representable. -/
def checkedAdd (a b : Nat) : Option Nat :=
  if a + b < U64 then some (a + b) else none

theorem checkedAdd_isSome (a b : Nat) :
    (checkedAdd a b).isSome = true ↔ a + b < U64 := by
  unfold checkedAdd
  by_cases h : a + b < U64 <;> simp [h]

theorem checkedAdd_value (a b n : Nat) :
    checkedAdd a b = some n ↔ (a + b < U64 ∧ n = a + b) := by
  unfold checkedAdd
  by_cases h : a + b < U64 <;> simp [h] <;> omega

/-- The kernel guard `a <= U64_MAX - b` (naturals, truncated subtraction) is
the representability condition of `a + b`. -/
theorem add_u64_guard_iff (a b : Nat)
    (hb : b < 18446744073709551616) :
    a ≤ 18446744073709551615 - b ↔ a + b < 18446744073709551616 := by
  omega

/-- Failure iff the sum leaves the range: no wraparound, no saturation. -/
theorem checkedAdd_none_iff (a b : Nat) :
    checkedAdd a b = none ↔ U64 ≤ a + b := by
  unfold checkedAdd
  by_cases h : a + b < U64 <;> simp [h] <;> omega

/-- Four components then a total: the total of an event's tokens exists exactly
when every partial sum fits, which for non-negative terms is the final sum. -/
theorem four_sum_fits (a b c d : Nat) :
    a + b < U64 → a + b + c < U64 → a + b + c + d < U64 →
      ∃ n, checkedAdd (a + b + c) d = some n ∧ n = a + b + c + d := by
  intro h1 h2 h3
  refine ⟨a + b + c + d, ?_, rfl⟩
  unfold checkedAdd
  simp [h3]

/-! ### I4. Watermark coverage, source selection and conservation -/

def minI (a b : Int) : Int := if a ≤ b then a else b
def maxI (a b : Int) : Int := if a ≤ b then b else a

/-- Cached sessions answer [start, min(end, w)); raw events answer
[max(start, w), end). Together they cover [start, end) exactly. -/
theorem watermark_cover (start e w t : Int) :
    inWin start e t ↔ (inWin start (minI e w) t ∨ inWin (maxI start w) e t) := by
  unfold inWin minI maxI
  split <;> split <;> omega

/-- The two ranges are disjoint: a timestamp is never counted twice. -/
theorem watermark_disjoint (start e w t : Int) :
    ¬ (inWin start (minI e w) t ∧ inWin (maxI start w) e t) := by
  unfold inWin minI maxI
  split <;> split <;> omega

/-- A timestamp at exactly w belongs to the live (raw) range. -/
theorem watermark_equality_is_live (start e w : Int) (h1 : start ≤ w) (h2 : w < e) :
    inWin (maxI start w) e w ∧ ¬ inWin start (minI e w) w := by
  unfold inWin minI maxI
  split <;> split <;> omega

/-- Source rules, as a function of the six partition facts. This is a
transcription of the contract table in design.md, written independently of
the Odin text. -/
inductive Src where
  | interior | todayWatermark | todaySessions | todayRaw
  | historicalRaw | historicalSessions | legacy
  deriving DecidableEq

def chooseSrc (isToday interior hasWm legacy rawNonempty sessionsNonempty : Bool) : Src :=
  if interior then .interior
  else if isToday then
    (if hasWm then .todayWatermark
     else if !rawNonempty && sessionsNonempty then .todaySessions
     else .todayRaw)
  else if legacy then .legacy
  else if !hasWm && rawNonempty then .historicalRaw
  else .historicalSessions

/-- The interior shortcut ignores raw rows and every other flag. -/
theorem interior_wins (a c d e f : Bool) : chooseSrc a true c d e f = .interior := by
  simp [chooseSrc]

/-- A watermark only ever applies to today. -/
theorem watermark_only_today (a b c d e f : Bool) :
    chooseSrc a b c d e f = .todayWatermark → a = true ∧ b = false ∧ c = true := by
  revert a b c d e f; decide

/-- A legacy partition is never today and never interior. -/
theorem legacy_not_today (a b c d e f : Bool) :
    chooseSrc a b c d e f = .legacy → a = false ∧ b = false := by
  revert a b c d e f; decide

/-- A nonempty raw partition wins on a non-legacy historical day without watermark. -/
theorem historical_raw_wins (c : Bool) :
    chooseSrc false false false false true c = .historicalRaw := by
  simp [chooseSrc]

/-- With a watermark, historical non-legacy days use cached sessions. -/
theorem historical_with_watermark_uses_sessions (e f : Bool) :
    chooseSrc false false true false e f = .historicalSessions := by
  simp [chooseSrc]

/-- Today without a watermark: raw if any, otherwise cached sessions. -/
theorem today_without_watermark (e f : Bool) :
    chooseSrc true false false false e f =
      (if !e && f then .todaySessions else .todayRaw) := by
  revert e f; decide

/-- The legacy allocation assigns the final row the residual. -/
def residual (c : Int) (prev : List Int) : Int := c - prev.sum

theorem residual_conserves (c : Int) (prev : List Int) :
    prev.sum + residual c prev = c := by
  unfold residual; omega

/-- Allocating shares and appending the residual always recovers the cached
cost exactly. -/
theorem allocation_sums_to_cached (c : Int) (prev : List Int) :
    (prev ++ [residual c prev]).sum = c := by
  have h := residual_conserves c prev
  simp only [List.sum_append, List.sum_cons, List.sum_nil]
  omega

/-- Split rows into a selected and an unselected part, keeping order. -/
def splitSel (p : Int → Bool) : List Int → List Int × List Int
  | [] => ([], [])
  | x :: xs =>
    if p x then (x :: (splitSel p xs).1, (splitSel p xs).2)
    else ((splitSel p xs).1, x :: (splitSel p xs).2)

/-- Disjoint selections that cover the rows recover the total. -/
theorem splitSel_conserves (p : Int → Bool) (xs : List Int) :
    (splitSel p xs).1.sum + (splitSel p xs).2.sum = xs.sum := by
  induction xs with
  | nil => simp [splitSel]
  | cons x xs ih =>
    by_cases h : p x = true <;> simp [splitSel, h, List.sum_cons] <;> omega

/-- With zero total raw weight every nonfinal share is zero and the final row
takes everything: the recipient depends on caller order. -/
theorem zero_weight_all_on_final (c : Int) (n : Nat) :
    (List.replicate n (0 : Int) ++ [residual c (List.replicate n 0)]).sum = c := by
  have h := allocation_sums_to_cached c (List.replicate n (0 : Int))
  exact h

/-! ### I5. Conservation of bucket projections -/

/-- Summing a projection by groups equals summing the input: partition the
costs into groups and add group totals. Stated for a two-way split, which
the n-way theorem `group_conservation_nway` below generalizes. -/
theorem group_conservation (xs : List Int) (p : Int → Bool) :
    (splitSel p xs).1.sum + (splitSel p xs).2.sum = xs.sum :=
  splitSel_conserves p xs

/-- Total of the rows whose key is `g`. Rows are `(key, cost)` pairs. -/
def groupTotal (g : Nat) : List (Nat × Int) → Int
  | [] => 0
  | (k, v) :: rest => (if k = g then v else 0) + groupTotal g rest

/-- Total of all costs, ignoring keys. -/
def rowsTotal : List (Nat × Int) → Int
  | [] => 0
  | (_, v) :: rest => v + rowsTotal rest

theorem sum_map_zero_of_ge (n k : Nat) (v : Int) (h : n ≤ k) :
    ((List.range n).map (fun g => if k = g then v else 0)).sum = 0 := by
  induction n with
  | zero => simp
  | succ n ih =>
    rw [List.range_succ, List.map_append, List.sum_append]
    have h1 := ih (by omega)
    have h2 : ¬ k = n := by omega
    simp [h1, h2]

theorem sum_ite_range (n k : Nat) (v : Int) (h : k < n) :
    ((List.range n).map (fun g => if k = g then v else 0)).sum = v := by
  induction n with
  | zero => omega
  | succ n ih =>
    rw [List.range_succ, List.map_append, List.sum_append]
    by_cases hk : k < n
    · have h1 := ih hk
      have h2 : ¬ k = n := by omega
      simp [h1, h2]
    · have hkn : k = n := by omega
      subst hkn
      have h1 := sum_map_zero_of_ge k k v (Nat.le_refl k)
      rw [h1]; simp

/-- n-way key-partition conservation: when every key is below `n`, adding
the totals of the `n` key groups recovers the total of all rows. -/
theorem group_conservation_nway (n : Nat) (rows : List (Nat × Int))
    (hk : ∀ r ∈ rows, r.1 < n) :
    ((List.range n).map (fun g => groupTotal g rows)).sum = rowsTotal rows := by
  induction rows with
  | nil =>
    simp [groupTotal, rowsTotal]
    induction n with
    | zero => simp
    | succ m ihm =>
      rw [List.range_succ, List.map_append, List.sum_append]
      simp [ihm]
  | cons r rest ih =>
    obtain ⟨k, v⟩ := r
    have hk' : ∀ r ∈ rest, r.1 < n := fun r hr => hk r (List.mem_cons_of_mem _ hr)
    have hkn : k < n := hk (k, v) (List.mem_cons_self ..)
    have ih' := ih hk'
    have step : ∀ m : Nat,
        ((List.range m).map (fun g => groupTotal g ((k, v) :: rest))).sum =
          ((List.range m).map (fun g => if k = g then v else 0)).sum +
            ((List.range m).map (fun g => groupTotal g rest)).sum := by
      intro m
      induction m with
      | zero => simp
      | succ m ihm =>
        rw [List.range_succ, List.map_append, List.sum_append, ihm]
        simp only [List.map_append, List.sum_append, List.map_cons, List.map_nil,
          List.sum_cons, List.sum_nil, groupTotal]
        omega
    rw [step, sum_ite_range n k v hkn, ih']
    simp [rowsTotal]

/-- A fully conserved allocation leaves a zero residual. -/
theorem residual_zero_of_conserved (c : Int) (prev : List Int) (h : prev.sum = c) :
    residual c prev = 0 := by
  unfold residual; omega

/-- Any share function over any weight list, closed by the residual row,
recovers the cached cost exactly (n-way allocation conservation). -/
theorem allocation_nway_conserves (c : Int) (ws : List Int) (f : Int → Int) :
    ((ws.map f) ++ [residual c (ws.map f)]).sum = c :=
  allocation_sums_to_cached c (ws.map f)

/-! ### Exact versus InexactCost quotients

`decimal_mul_div c w r` is `c * w / r` as a finite decimal. It succeeds
exactly when some power of ten makes `r` divide `c * w`; otherwise the
Odin code returns `InexactCost`. -/

/-- `c * w / r` has a finite decimal expansion. -/
def FiniteQuotient (c w r : Nat) : Prop := ∃ k : Nat, r ∣ c * w * 10 ^ k

/-- Divisible quotients are exact (with zero extra decimal places). -/
theorem exact_of_dvd (c w r : Nat) (h : r ∣ c * w) : FiniteQuotient c w r :=
  ⟨0, by simpa using h⟩

/-- Dividing by a power of ten is always exact. -/
theorem exact_pow_ten (c w k : Nat) : FiniteQuotient c w (10 ^ k) :=
  ⟨k, ⟨c * w, Nat.mul_comm _ _⟩⟩

theorem pow_ten_mod_three (k : Nat) : 10 ^ k % 3 = 1 := by
  induction k with
  | zero => decide
  | succ k ih => rw [Nat.pow_succ]; omega

/-- Share `1/3` of any unit cost is inexact: no power of ten is divisible
by three, so the Odin kernel must report `InexactCost`. -/
theorem one_third_inexact : ¬ FiniteQuotient 1 1 3 := by
  rintro ⟨k, hk⟩
  have h := pow_ten_mod_three k
  have := Nat.mod_eq_zero_of_dvd (by simpa using hk)
  omega

/-- Exact (`FiniteQuotient`) shares of a cached cost that sum to the cost
leave nothing for the residual, so exact division conserves cached cost. -/
theorem exact_shares_conserve (c : Int) (shares : List Int) (h : shares.sum = c) :
    (shares ++ [residual c shares]).sum = c ∧ residual c shares = 0 :=
  ⟨allocation_sums_to_cached c shares, residual_zero_of_conserved c shares h⟩

end UsageWindows
