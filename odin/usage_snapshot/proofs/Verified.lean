/-!
Independent mathematical contracts and proofs for `odin/usage_snapshot`.

Everything below is stated over mathematical naturals, integers, lists, finite
tuples and explicit state transitions using Lean 4 stdlib only, with zero
`sorry`, zero custom axioms and no Odin runtime imports. The theorems establish
the formal obligations of `odin/usage_snapshot/design.md` (I1–I4 and PF1):

1. I3 / PF1 (Disjoint partition conservation): grouping any event list by any
   decidable key function produces duplicate-free keys and conserves every
   additive column (`events`, `input`, `output`, `creation`, `read`,
   `totalTokens`, `cost`, `unpriced`, `estimated`), plus filter splitting and
   fixed-width (`u64` / 96-bit) group representability from grand-total bounds.
2. I2 / PF1 (Pricing arithmetic): 200k tier reconstruction, valid creation
   split conservation and equivalence to the Rust formula (with invalid splits
   rejected as unpriced rather than overbilled), exact 1/100 picodollar rate
   scaling, single-pass nearest-even rounding half-unit error bound, midpoint
   evenness, monotonicity, 96-bit fixed-width bound, and executable PR1/PR2
   boundary checks.
3. I3 / PF1 (Budget arithmetic): `S + remaining = B + overage`, mutual
   exclusion (`remaining = 0 ∨ overage = 0`), visual fraction clamp
   (`visNum ≤ visDen`), exact percentage identities, and 128-bit safety under
   96-bit fixed-scale inputs.
4. I3 / I4 (Intervals, regenerative 5-hour blocks & coverage): half-open
   instant membership, clipping to `now` (including future collapse),
   regenerative 5-hour quiet-gap block reset invariance over arbitrary unseen
   prefix history, `Current`/`Historical` eligibility, and cost/token quality
   separation.
5. I1 / PF1 (Ticket fencing, high-water marks & rollback): mismatched,
   superseded, cancelled, duplicate, and post-destroy tickets cannot publish;
   failed `finish` preserves published data, high-water marks and rate
   revisions; accepted commits preserve monotonic generations, non-regressing
   `Fresh` cutoffs, retained marks across `Missing`, and monotonic rate
   revisions.

Scope note: these proofs verify the mathematical contracts over pure models;
they do not certify external timezone history, file I/O, JSON parsing,
allocator behavior or Odin code generation.

Run with:
  `mise exec -- .raven/raven lean prove odin/usage_snapshot/proofs/Verified.lean`
-/

namespace UsageSnapshot

/-! ### 1. I3 / PF1 — Disjoint key partition conservation by list induction -/

/-- Additive columns carried by every usage event and summary partition. -/
structure Totals where
  events    : Nat
  input     : Nat
  output    : Nat
  creation  : Nat
  read      : Nat
  cost      : Nat -- known USD in integer picodollars (10^-12 USD)
  unpriced  : Nat
  estimated : Nat
  deriving DecidableEq, Repr

def Totals.zero : Totals :=
  { events := 0, input := 0, output := 0, creation := 0, read := 0
  , cost := 0, unpriced := 0, estimated := 0 }

def Totals.add (a b : Totals) : Totals :=
  { events    := a.events + b.events
    input     := a.input + b.input
    output    := a.output + b.output
    creation  := a.creation + b.creation
    read      := a.read + b.read
    cost      := a.cost + b.cost
    unpriced  := a.unpriced + b.unpriced
    estimated := a.estimated + b.estimated }

def Totals.totalTokens (t : Totals) : Nat :=
  t.input + t.output + t.creation + t.read

def Totals.le (a b : Totals) : Prop :=
  a.events ≤ b.events ∧
  a.input ≤ b.input ∧
  a.output ≤ b.output ∧
  a.creation ≤ b.creation ∧
  a.read ≤ b.read ∧
  a.cost ≤ b.cost ∧
  a.unpriced ≤ b.unpriced ∧
  a.estimated ≤ b.estimated

theorem Totals.zero_add (a : Totals) : Totals.zero.add a = a := by
  cases a; simp [Totals.zero, Totals.add]

theorem Totals.add_zero (a : Totals) : a.add Totals.zero = a := by
  cases a; simp [Totals.zero, Totals.add]

theorem Totals.add_comm (a b : Totals) : a.add b = b.add a := by
  cases a; cases b
  simp only [Totals.add]
  congr 1 <;> omega

theorem Totals.add_assoc (a b c : Totals) : (a.add b).add c = a.add (b.add c) := by
  cases a; cases b; cases c
  simp only [Totals.add]
  congr 1 <;> omega

theorem Totals.totalTokens_zero : Totals.zero.totalTokens = 0 := by
  rfl

theorem Totals.totalTokens_add (a b : Totals) :
    (a.add b).totalTokens = a.totalTokens + b.totalTokens := by
  simp [Totals.add, Totals.totalTokens]; omega

theorem Totals.le_refl (a : Totals) : a.le a := by
  exact ⟨Nat.le_refl _, Nat.le_refl _, Nat.le_refl _, Nat.le_refl _,
         Nat.le_refl _, Nat.le_refl _, Nat.le_refl _, Nat.le_refl _⟩

theorem Totals.le_trans {a b c : Totals} (h1 : a.le b) (h2 : b.le c) : a.le c := by
  rcases h1 with ⟨e1, i1, o1, c1, r1, k1, u1, s1⟩
  rcases h2 with ⟨e2, i2, o2, c2, r2, k2, u2, s2⟩
  exact ⟨Nat.le_trans e1 e2, Nat.le_trans i1 i2, Nat.le_trans o1 o2,
         Nat.le_trans c1 c2, Nat.le_trans r1 r2, Nat.le_trans k1 k2,
         Nat.le_trans u1 u2, Nat.le_trans s1 s2⟩

theorem Totals.le_add_left (a b : Totals) : a.le (a.add b) := by
  simp [Totals.le, Totals.add]

theorem Totals.le_add_right (a b : Totals) : b.le (a.add b) := by
  simp [Totals.le, Totals.add]

theorem Totals.totalTokens_le_of_le {a b : Totals} (h : a.le b) :
    a.totalTokens ≤ b.totalTokens := by
  rcases h with ⟨_, hi, ho, hc, hr, _, _, _⟩
  simp only [Totals.totalTokens]
  omega

/-- Direct sum of totals across an event list. -/
def sumTotals : List Totals → Totals
  | [] => Totals.zero
  | x :: xs => x.add (sumTotals xs)

theorem sumTotals_append (xs ys : List Totals) :
    sumTotals (xs ++ ys) = (sumTotals xs).add (sumTotals ys) := by
  induction xs with
  | nil => simp [sumTotals, Totals.zero_add]
  | cons x rest ih =>
    simp only [List.cons_append, sumTotals, ih, Totals.add_assoc]

/-- Filtering splits every additive column cleanly between matching and non-matching rows. -/
theorem sumTotals_filter_split (p : α → Bool) (val : α → Totals) (xs : List α) :
    (sumTotals ((xs.filter p).map val)).add
      (sumTotals ((xs.filter (fun x => !p x)).map val)) =
    sumTotals (xs.map val) := by
  induction xs with
  | nil => simp [sumTotals, Totals.zero_add]
  | cons x rest ih =>
    cases hp : p x with
    | true =>
      simp only [List.filter_cons, hp, Bool.not_true, Bool.false_eq_true, ite_true, ite_false,
                 List.map_cons, sumTotals]
      rw [Totals.add_assoc, ih]
    | false =>
      simp only [List.filter_cons, hp, Bool.not_false, Bool.false_eq_true, ite_true, ite_false,
                 List.map_cons, sumTotals]
      rw [← Totals.add_assoc, Totals.add_comm _ (val x), Totals.add_assoc, ih]

theorem sumTotals_filter_le (p : α → Bool) (val : α → Totals) (xs : List α) :
    (sumTotals ((xs.filter p).map val)).le (sumTotals (xs.map val)) := by
  rw [← sumTotals_filter_split p val xs]
  exact Totals.le_add_left _ _

/-- Insert one `(key, totals)` contribution into a key-unique association table. -/
def insertGroup [DecidableEq K] (k : K) (t : Totals) : List (K × Totals) → List (K × Totals)
  | [] => [(k, t)]
  | (k', t') :: rest =>
    if k = k' then
      (k', t'.add t) :: rest
    else
      (k', t') :: insertGroup k t rest

/-- Partition an event list by an arbitrary key projection `key : α → K`. -/
def partitionBy [DecidableEq K] (key : α → K) (val : α → Totals) :
    List α → List (K × Totals)
  | [] => []
  | x :: xs => insertGroup (key x) (val x) (partitionBy key val xs)

/-- Sum every group in a partition table. -/
def sumGroups (gs : List (K × Totals)) : Totals :=
  sumTotals (gs.map Prod.snd)

theorem mem_keys_insertGroup [DecidableEq K] (k : K) (t : Totals)
    (gs : List (K × Totals)) (q : K) :
    q ∈ (insertGroup k t gs).map Prod.fst ↔ q = k ∨ q ∈ gs.map Prod.fst := by
  induction gs with
  | nil => simp [insertGroup]
  | cons g rest ih =>
    rcases g with ⟨k', t'⟩
    unfold insertGroup
    by_cases h : k = k'
    · subst h
      simp only [ite_true, List.map_cons, List.mem_cons]
      constructor
      · intro h1; exact Or.inr h1
      · intro h1
        rcases h1 with rfl | h2
        · exact Or.inl rfl
        · exact h2
    · simp only [h, ite_false, List.map_cons, List.mem_cons, ih]
      constructor
      · intro h1
        rcases h1 with rfl | rfl | h2
        · exact Or.inr (Or.inl rfl)
        · exact Or.inl rfl
        · exact Or.inr (Or.inr h2)
      · intro h1
        rcases h1 with rfl | rfl | h2
        · exact Or.inr (Or.inl rfl)
        · exact Or.inl rfl
        · exact Or.inr (Or.inr h2)

/-- `insertGroup` preserves uniqueness of partition keys. -/
theorem nodup_keys_insertGroup [DecidableEq K] (k : K) (t : Totals)
    (gs : List (K × Totals)) (hnd : (gs.map Prod.fst).Nodup) :
    ((insertGroup k t gs).map Prod.fst).Nodup := by
  induction gs with
  | nil => simp [insertGroup]
  | cons g rest ih =>
    rcases g with ⟨k', t'⟩
    simp only [List.map_cons, List.nodup_cons] at hnd
    unfold insertGroup
    by_cases h : k = k'
    · subst h
      simp only [ite_true, List.map_cons, List.nodup_cons]
      exact hnd
    · simp only [h, ite_false, List.map_cons, List.nodup_cons]
      refine ⟨?_, ih hnd.2⟩
      intro hmem
      rw [mem_keys_insertGroup] at hmem
      rcases hmem with rfl | hrest
      · exact h rfl
      · exact hnd.1 hrest

/-- Every partition produced by `partitionBy` has strictly disjoint (unique) keys. -/
theorem partitionBy_keys_nodup [DecidableEq K] (key : α → K) (val : α → Totals)
    (xs : List α) :
    ((partitionBy key val xs).map Prod.fst).Nodup := by
  induction xs with
  | nil => simp [partitionBy]
  | cons x rest ih =>
    exact nodup_keys_insertGroup (key x) (val x) (partitionBy key val rest) ih

theorem sumGroups_insertGroup [DecidableEq K] (k : K) (t : Totals)
    (gs : List (K × Totals)) :
    sumGroups (insertGroup k t gs) = (sumGroups gs).add t := by
  induction gs with
  | nil => simp [insertGroup, sumGroups, sumTotals, Totals.zero_add, Totals.add_zero]
  | cons g rest ih =>
    rcases g with ⟨k', t'⟩
    unfold insertGroup
    by_cases h : k = k'
    · subst h
      simp only [ite_true, sumGroups, List.map_cons, sumTotals]
      rw [Totals.add_assoc, Totals.add_comm t (sumTotals (rest.map Prod.snd)), ← Totals.add_assoc]
    · simp only [h, ite_false, sumGroups, List.map_cons, sumTotals]
      simp only [sumGroups] at ih
      rw [ih, Totals.add_assoc]

/-- Fundamental partition conservation theorem (I3 / PF1):
folding any disjoint key partition recovers every additive total identically. -/
theorem partitionBy_conserves_totals [DecidableEq K] (key : α → K) (val : α → Totals)
    (xs : List α) :
    sumGroups (partitionBy key val xs) = sumTotals (xs.map val) := by
  induction xs with
  | nil => simp [partitionBy, sumGroups, sumTotals]
  | cons x rest ih =>
    simp only [partitionBy, List.map_cons, sumTotals]
    rw [sumGroups_insertGroup, ih, Totals.add_comm]

/-- Conservation of total tokens across any key partition. -/
theorem partitionBy_conserves_totalTokens [DecidableEq K] (key : α → K) (val : α → Totals)
    (xs : List α) :
    (sumGroups (partitionBy key val xs)).totalTokens = (sumTotals (xs.map val)).totalTokens :=
  congrArg Totals.totalTokens (partitionBy_conserves_totals key val xs)

/-- Every element of a `Totals` list is componentwise `≤` the list sum. -/
theorem mem_le_sumTotals (t : Totals) (ts : List Totals) (h : t ∈ ts) :
    t.le (sumTotals ts) := by
  induction ts with
  | nil => cases h
  | cons x rest ih =>
    simp only [List.mem_cons] at h
    rcases h with rfl | hrest
    · exact Totals.le_add_left t (sumTotals rest)
    · exact Totals.le_trans (ih hrest) (Totals.le_add_right x (sumTotals rest))

/-- Every individual group in any key partition is bounded by the grand totals. -/
theorem partitionBy_group_le_grand [DecidableEq K] (key : α → K) (val : α → Totals)
    (xs : List α) (k : K) (t : Totals) (h : (k, t) ∈ partitionBy key val xs) :
    t.le (sumTotals (xs.map val)) := by
  rw [← partitionBy_conserves_totals key val xs]
  unfold sumGroups
  apply mem_le_sumTotals t ((partitionBy key val xs).map Prod.snd)
  exact List.mem_map.mpr ⟨(k, t), h, rfl⟩

/-- Fixed-width representability bound (PF1): if the grand totals fit in `u64`
token/count bounds and 96-bit picodollar cost bounds, then every single group
in every disjoint key partition fits without overflow. -/
theorem partitionBy_group_fits_fixed_width [DecidableEq K] (key : α → K) (val : α → Totals)
    (xs : List α) (k : K) (t : Totals) (h : (k, t) ∈ partitionBy key val xs)
    (hTok : (sumTotals (xs.map val)).totalTokens < 2^64)
    (hCost : (sumTotals (xs.map val)).cost < 2^96)
    (hEv : (sumTotals (xs.map val)).events < 2^64)
    (hUnp : (sumTotals (xs.map val)).unpriced < 2^64)
    (hEst : (sumTotals (xs.map val)).estimated < 2^64) :
    t.input < 2^64 ∧ t.output < 2^64 ∧ t.creation < 2^64 ∧ t.read < 2^64 ∧
    t.totalTokens < 2^64 ∧ t.cost < 2^96 ∧
    t.events < 2^64 ∧ t.unpriced < 2^64 ∧ t.estimated < 2^64 := by
  have hle := partitionBy_group_le_grand key val xs k t h
  have htokLe := Totals.totalTokens_le_of_le hle
  rcases hle with ⟨he, _, _, _, _, hc, hu, hs⟩
  have hgt : t.totalTokens < 2^64 := Nat.lt_of_le_of_lt htokLe hTok
  simp only [Totals.totalTokens] at hgt
  exact ⟨by omega, by omega, by omega, by omega, by simp [Totals.totalTokens]; omega,
         Nat.lt_of_le_of_lt hc hCost,
         Nat.lt_of_le_of_lt he hEv,
         Nat.lt_of_le_of_lt hu hUnp,
         Nat.lt_of_le_of_lt hs hEst⟩

/-! ### 2. I2 / PF1 — Pricing arithmetic, tiers, creation splits, and rounding -/

def TIER_THRESHOLD : Nat := 200000

def tierLow (n threshold : Nat) : Nat := min n threshold
def tierHigh (n threshold : Nat) : Nat := n - threshold

def tierCost (n threshold base upper : Nat) : Nat :=
  tierLow n threshold * base + tierHigh n threshold * upper

/-- Tier counts reconstruct `n` identically for every `n` and `threshold`. -/
theorem tier_reconstruct (n threshold : Nat) :
    tierLow n threshold + tierHigh n threshold = n := by
  unfold tierLow tierHigh
  omega

theorem tier_low_le_threshold (n threshold : Nat) :
    tierLow n threshold ≤ threshold := by
  unfold tierLow
  omega

theorem tier_high_zero_of_le (n threshold : Nat) (h : n ≤ threshold) :
    tierHigh n threshold = 0 := by
  unfold tierHigh
  omega

/-- When the upper tier equals the base rate, tiered pricing collapses to `n * base`. -/
theorem tierCost_flat (n threshold base : Nat) :
    tierCost n threshold base base = n * base := by
  unfold tierCost
  rw [← Nat.add_mul, tier_reconstruct]

theorem tierCost_at_or_below_threshold (n threshold base upper : Nat)
    (h : n ≤ threshold) :
    tierCost n threshold base upper = n * base := by
  unfold tierCost tierLow tierHigh
  have hmin : min n threshold = n := Nat.min_eq_left h
  have hsub : n - threshold = 0 := Nat.sub_eq_zero_of_le h
  simp [hmin, hsub]

/-- Validated split of cache-creation tokens into 5m and 1h lanes. -/
inductive CreationSplit where
  | valid (five oneHour : Nat)
  | invalidSplit
  deriving DecidableEq, Repr

def splitCreation (creation c5 c1 : Nat) : CreationSplit :=
  if c5 + c1 ≤ creation then
    .valid (creation - c1) c1
  else
    .invalidSplit

/-- Valid creation splits conserve `creation` exactly, preserve `c5`, and match
the Rust reference expression `c5 + (creation - (c5 + c1))`. -/
theorem splitCreation_valid_conserves (creation c5 c1 : Nat)
    (h : c5 + c1 ≤ creation) :
    splitCreation creation c5 c1 = .valid (creation - c1) c1 ∧
      (creation - c1) + c1 = creation ∧
      c5 ≤ creation - c1 ∧
      creation - c1 = c5 + (creation - (c5 + c1)) := by
  refine ⟨by simp [splitCreation, h], by omega, by omega, by omega⟩

/-- Inconsistent creation splits (`c5 + c1 > creation`) are rejected as
`invalidSplit` so no event is ever billed for more tokens than observed. -/
theorem splitCreation_invalid_iff (creation c5 c1 : Nat) :
    splitCreation creation c5 c1 = .invalidSplit ↔ creation < c5 + c1 := by
  unfold splitCreation
  by_cases h : c5 + c1 ≤ creation
  · simp only [h, ite_true, reduceCtorEq, false_iff]; omega
  · simp only [h, ite_false, true_iff]; omega

/-- Exact rate representations in 1/100 picodollars (`10^-14` USD per token). -/
def explicitRate100 (ratePico : Nat) : Nat := 100 * ratePico
def defaultReadRate100 (inputPico : Nat) : Nat := 10 * inputPico
def default5mRate100 (inputPico : Nat) : Nat := 125 * inputPico
def default1hRate100 (inputPico : Nat) : Nat := 200 * inputPico

theorem defaultRead_exact_ratio (r : Nat) :
    10 * defaultReadRate100 r = explicitRate100 r := by
  unfold defaultReadRate100 explicitRate100; omega

theorem default5m_exact_ratio (r : Nat) :
    4 * default5mRate100 r = 5 * explicitRate100 r := by
  unfold default5mRate100 explicitRate100; omega

theorem default1h_exact_ratio (r : Nat) :
    default1hRate100 r = 2 * explicitRate100 r := by
  unfold default1hRate100 explicitRate100; omega

/-- Single-pass round-to-nearest-even from 1/100 picodollars to integer picodollars. -/
def roundHalfToEven100 (x : Nat) : Nat :=
  let q := x / 100
  let r := x % 100
  if r < 50 then q
  else if r > 50 then q + 1
  else if q % 2 == 1 then q + 1
  else q

/-- Nearest-even rounding error is at most half a picodollar (`50/100`) for all `x`. -/
theorem roundHalfToEven100_error_bound (x : Nat) :
    100 * roundHalfToEven100 x ≤ x + 50 ∧ x ≤ 100 * roundHalfToEven100 x + 50 := by
  unfold roundHalfToEven100
  have hdiv : x = 100 * (x / 100) + x % 100 := (Nat.div_add_mod x 100).symm
  have hmod : x % 100 < 100 := Nat.mod_lt x (by decide)
  by_cases h1 : x % 100 < 50
  · simp only [h1, ite_true]; omega
  · by_cases h2 : x % 100 > 50
    · simp only [h1, h2, ite_false, ite_true]; omega
    · simp only [h1, h2, ite_false]
      cases hpar : ((x / 100) % 2 == 1) <;> simp <;> omega

/-- Exact integer picodollar quantities are never altered by rounding. -/
theorem roundHalfToEven100_exact_multiple (k : Nat) :
    roundHalfToEven100 (100 * k) = k := by
  unfold roundHalfToEven100
  have h1 : (100 * k) / 100 = k := by omega
  have h2 : (100 * k) % 100 = 0 := by omega
  simp [h1, h2]

/-- Every half-picodollar tie rounds to an even integer picodollar. -/
theorem roundHalfToEven100_midpoint_even (q : Nat) :
    roundHalfToEven100 (100 * q + 50) % 2 = 0 := by
  unfold roundHalfToEven100
  dsimp only
  have h1 : (100 * q + 50) / 100 = q := by omega
  have h2 : (100 * q + 50) % 100 = 50 := by omega
  rw [h1, h2]
  have hlt : ¬(50 < 50) := by omega
  simp only [hlt, ite_false]
  cases hpar : (q % 2 == 1) with
  | true =>
    simp only [beq_iff_eq] at hpar
    simp only [ite_true]
    omega
  | false =>
    simp only [beq_eq_false_iff_ne] at hpar
    simp only [Bool.false_eq_true, ite_false]
    omega

/-- Rounding to nearest-even is monotone on `Nat`. -/
theorem roundHalfToEven100_mono {x y : Nat} (h : x ≤ y) :
    roundHalfToEven100 x ≤ roundHalfToEven100 y := by
  unfold roundHalfToEven100
  dsimp only
  have hqx : x = 100 * (x / 100) + x % 100 := (Nat.div_add_mod x 100).symm
  have hqy : y = 100 * (y / 100) + y % 100 := (Nat.div_add_mod y 100).symm
  have hmx : x % 100 < 100 := Nat.mod_lt x (by decide)
  have hmy : y % 100 < 100 := Nat.mod_lt y (by decide)
  by_cases hx1 : x % 100 < 50 <;> by_cases hy1 : y % 100 < 50
  · simp only [hx1, hy1, ite_true]; omega
  · simp only [hx1, hy1, ite_true, ite_false]
    split
    · omega
    · split <;> omega
  · simp only [hx1, hy1, ite_true, ite_false]
    split
    · omega
    · split <;> omega
  · simp only [hx1, hy1, ite_false]
    by_cases hx2 : x % 100 > 50 <;> by_cases hy2 : y % 100 > 50
    · simp only [hx2, hy2, ite_true]; omega
    · simp only [hx2, hy2, ite_true, ite_false]
      split <;> omega
    · simp only [hx2, hy2, ite_true, ite_false]
      split <;> omega
    · simp only [hx2, hy2, ite_false]
      cases hpx : ((x / 100) % 2 == 1) <;> cases hpy : ((y / 100) % 2 == 1)
      · simp
        omega
      · simp
        omega
      · simp only [beq_iff_eq] at hpx
        simp only [beq_eq_false_iff_ne] at hpy
        simp only [ite_true, Bool.false_eq_true, ite_false]
        omega
      · simp
        omega

/-- Fixed-width 96-bit representability bound after rounding. -/
theorem roundHalfToEven100_fixed_bound (x : Nat)
    (h : x ≤ 100 * (2^96 - 1) + 49) :
    roundHalfToEven100 x < 2^96 := by
  have h1 : roundHalfToEven100 x ≤ roundHalfToEven100 (100 * (2^96 - 1) + 49) :=
    roundHalfToEven100_mono h
  have h2 : roundHalfToEven100 (100 * (2^96 - 1) + 49) = 2^96 - 1 := by
    unfold roundHalfToEven100
    have hdiv : (100 * (2^96 - 1) + 49) / 100 = 2^96 - 1 := by omega
    have hmod : (100 * (2^96 - 1) + 49) % 100 = 49 := by omega
    simp [hdiv, hmod]
  omega

/-- Executable rate entry in picodollars per token (`Option` distinguishes explicit 0 from absent). -/
structure RateEntry where
  input         : Nat
  output        : Nat
  cacheRead     : Option Nat := none
  cache5m       : Option Nat := none
  cache1h       : Option Nat := none
  inputUpper    : Option Nat := none
  outputUpper   : Option Nat := none
  readUpper     : Option Nat := none
  creationUpper : Option Nat := none
  deriving DecidableEq, Repr

/-- Exact event cost in 1/100 picodollars before single-pass rounding, or `none` on `InvalidSplit`. -/
def priceEvent100 (r : RateEntry)
    (inp out creat read c5 c1 : Nat) : Option Nat :=
  match splitCreation creat c5 c1 with
  | .invalidSplit => none
  | .valid five oneH =>
    let inBase := explicitRate100 r.input
    let outBase := explicitRate100 r.output
    let rdBase := match r.cacheRead with
      | some v => explicitRate100 v
      | none   => defaultReadRate100 r.input
    let c5Base := match r.cache5m with
      | some v => explicitRate100 v
      | none   => default5mRate100 r.input
    let c1Base := match r.cache1h with
      | some v => explicitRate100 v
      | none   => default1hRate100 r.input
    let inUp := match r.inputUpper with | some v => explicitRate100 v | none => inBase
    let outUp := match r.outputUpper with | some v => explicitRate100 v | none => outBase
    let rdUp := match r.readUpper with | some v => explicitRate100 v | none => rdBase
    let crUp5 := match r.creationUpper with | some v => explicitRate100 v | none => c5Base
    let crUp1 := match r.creationUpper with | some v => explicitRate100 v | none => c1Base
    some (
      tierCost inp TIER_THRESHOLD inBase inUp +
      tierCost out TIER_THRESHOLD outBase outUp +
      tierCost read TIER_THRESHOLD rdBase rdUp +
      tierCost five TIER_THRESHOLD c5Base crUp5 +
      tierCost oneH TIER_THRESHOLD c1Base crUp1
    )

/-- Convert one priced/unpriced event into its additive `Totals` contribution. -/
def eventTotals (inp out creat read c5 c1 : Nat)
    (rate : Option (RateEntry × Bool)) : Totals :=
  match rate with
  | none =>
    { events := 1, input := inp, output := out, creation := creat, read := read
    , cost := 0, unpriced := 1, estimated := 0 }
  | some (r, isEstimated) =>
    match priceEvent100 r inp out creat read c5 c1 with
    | none =>
      { events := 1, input := inp, output := out, creation := creat, read := read
      , cost := 0, unpriced := 1, estimated := 0 }
    | some cost100 =>
      { events := 1, input := inp, output := out, creation := creat, read := read
      , cost := roundHalfToEven100 cost100
      , unpriced := 0
      , estimated := if isEstimated then 1 else 0 }

/-- Unpriced events (missing rate or invalid split) always contribute zero known
cost, unpriced count 1, and preserve all four primary token counters. -/
theorem eventTotals_invalidSplit_unpriced (inp out creat read c5 c1 : Nat)
    (r : RateEntry) (est : Bool) (h : creat < c5 + c1) :
    let t := eventTotals inp out creat read c5 c1 (some (r, est))
    t.cost = 0 ∧ t.unpriced = 1 ∧ t.estimated = 0 ∧
      t.input = inp ∧ t.output = out ∧ t.creation = creat ∧ t.read = read := by
  have hinv : splitCreation creat c5 c1 = .invalidSplit :=
    (splitCreation_invalid_iff creat c5 c1).mpr h
  simp [eventTotals, priceEvent100, hinv]

/-- PR1 boundary vectors checked against the executable contract. -/
theorem pr1_ties_to_even :
    roundHalfToEven100 50 = 0 ∧ roundHalfToEven100 150 = 2 ∧
    roundHalfToEven100 250 = 2 ∧ roundHalfToEven100 350 = 4 := by
  decide

theorem pr1_pricing_tests_123 :
    let r : RateEntry := {
      input := 1000000,
      output := 2000000,
      cacheRead := some 500000,
      cache5m := some 3000000,
      cache1h := some 4000000,
      inputUpper := some 2000000,
    }
    (priceEvent100 r 250000 0 100 40 20 30).map roundHalfToEven100 = some 300350000000 := by
  decide

theorem pr1_sonnet_defaults_zero_input :
    let r : RateEntry := { input := 3000000, output := 15000000 }
    (priceEvent100 r 0 0 100 40 0 30).map roundHalfToEven100 = some 454500000 := by
  decide

/-! ### 3. I3 / PF1 — Budget conservation, mutual exclusion, clamp, and 128-bit safety -/

structure BudgetSummary where
  spent     : Nat
  cap       : Nat
  remaining : Nat
  overage   : Nat
  pctNum    : Nat -- exact percentage = pctNum / pctDen
  pctDen    : Nat
  visNum    : Nat -- exact visual fraction = visNum / visDen
  visDen    : Nat
  deriving DecidableEq, Repr

def computeBudget (spent cap : Nat) : BudgetSummary :=
  { spent     := spent
    cap       := cap
    remaining := cap - spent
    overage   := spent - cap
    pctNum    := 100 * spent
    pctDen    := cap
    visNum    := min spent cap
    visDen    := cap }

/-- Budget conservation: `S + remaining = B + overage`. -/
theorem budget_conservation (spent cap : Nat) :
    let b := computeBudget spent cap
    b.spent + b.remaining = b.cap + b.overage := by
  simp [computeBudget]; omega

/-- Mutual exclusion: remaining and overage cannot both be positive. -/
theorem budget_remaining_or_overage_zero (spent cap : Nat) :
    let b := computeBudget spent cap
    b.remaining = 0 ∨ b.overage = 0 := by
  simp [computeBudget]; omega

/-- Visual fraction is always clamped to `[0, 1]` (`visNum ≤ visDen`). -/
theorem budget_visual_clamped (spent cap : Nat) :
    (computeBudget spent cap).visNum ≤ (computeBudget spent cap).visDen := by
  simp [computeBudget]; omega

/-- At or above cap, the visual ring is full (`visNum = visDen`). -/
theorem budget_visual_full_at_or_over_cap (spent cap : Nat) (h : cap ≤ spent) :
    (computeBudget spent cap).visNum = (computeBudget spent cap).visDen := by
  simp [computeBudget]; omega

theorem budget_pct_identities (cap : Nat) :
    (computeBudget 0 cap).pctNum = 0 ∧
    (computeBudget cap cap).pctNum = 100 * (computeBudget cap cap).pctDen := by
  simp [computeBudget]

/-- 128-bit safety: for all 96-bit fixed-scale spend and cap values, the
percentage numerator fits comfortably in `u128`, and remaining/overage stay
within the 96-bit fixed scale. -/
theorem budget_fixed_width_safe (spent cap : Nat)
    (hS : spent < 2^96) (hB : cap < 2^96) :
    let b := computeBudget spent cap
    b.pctNum < 2^128 ∧ b.remaining < 2^96 ∧ b.overage < 2^96 := by
  simp only [computeBudget]
  refine ⟨?_, by omega, by omega⟩
  have h100 : 100 < 2^32 := by decide
  have hmul : 100 * spent < 2^32 * 2^96 := Nat.mul_lt_mul_of_lt_of_lt h100 hS
  have hpow : 2^32 * 2^96 = 2^128 := (Nat.pow_add 2 32 96).symm
  omega

/-! ### 4. I3 / I4 — Instants, clipping, regenerative 5-hour blocks, and coverage -/

def NANOS_PER_SECOND : Nat := 1000000000
def FIVE_HOURS_NS : Int := 5 * 3600 * 1000000000
def ONE_HOUR_NS : Int := 3600 * 1000000000

structure Instant where
  secs  : Int
  nanos : Nat
  deriving DecidableEq, Repr

def Instant.flatNs (t : Instant) : Int :=
  t.secs * (NANOS_PER_SECOND : Int) + (t.nanos : Int)

def instLt (a b : Instant) : Bool :=
  decide (a.secs < b.secs ∨ (a.secs = b.secs ∧ a.nanos < b.nanos))

def instLe (a b : Instant) : Bool :=
  !instLt b a

def inHalfOpen (t start end_ : Instant) : Bool :=
  instLe start t && instLt t end_

theorem instLt_iff_flatNs_lt (a b : Instant)
    (ha : a.nanos < NANOS_PER_SECOND) (hb : b.nanos < NANOS_PER_SECOND) :
    instLt a b = true ↔ a.flatNs < b.flatNs := by
  unfold instLt Instant.flatNs NANOS_PER_SECOND at *
  simp only [decide_eq_true_eq]
  omega

theorem inHalfOpen_iff_flatNs (t start end_ : Instant)
    (ht : t.nanos < NANOS_PER_SECOND) (hs : start.nanos < NANOS_PER_SECOND)
    (he : end_.nanos < NANOS_PER_SECOND) :
    inHalfOpen t start end_ = true ↔ start.flatNs ≤ t.flatNs ∧ t.flatNs < end_.flatNs := by
  unfold inHalfOpen instLe
  simp only [Bool.and_eq_true, Bool.not_eq_true']
  have h1 := instLt_iff_flatNs_lt t start ht hs
  have h2 := instLt_iff_flatNs_lt t end_ ht he
  constructor
  · intro ⟨hns, hte⟩
    refine ⟨?_, h2.mp hte⟩
    by_cases hlt : t.flatNs < start.flatNs
    · have htr : instLt t start = true := h1.mpr hlt
      rw [htr] at hns
      cases hns
    · omega
  · intro ⟨hst, hte⟩
    refine ⟨?_, h2.mpr hte⟩
    cases h : instLt t start with
    | false => rfl
    | true =>
      have := h1.mp h
      omega

/-- An empty half-open interval `[a, a)` contains no instants. -/
theorem inHalfOpen_empty (t a : Instant) : inHalfOpen t a a = false := by
  unfold inHalfOpen instLe instLt
  cases h : decide (a.secs < t.secs ∨ a.secs = t.secs ∧ a.nanos < t.nanos) <;>
    cases h2 : decide (t.secs < a.secs ∨ t.secs = a.secs ∧ t.nanos < a.nanos) <;>
    simp_all <;> omega

/-- PR2 Antigravity cutover predicate (`t.secs < cutoff` agrees with `t < (cutoff, 0)`). -/
theorem antigravity_cutoff_equiv (t : Instant) (cutoff : Int) :
    decide (t.secs < cutoff) = instLt t { secs := cutoff, nanos := 0 } := by
  unfold instLt
  by_cases h : t.secs < cutoff
  · simp [h]
  · simp [h]

/-- Interval clipping to `now` (in flat nanoseconds). Mirrors Odin
`clip_interval`: `end' = min end now`, raised to `start` when below it, so a
reversed input (`end_ < start`) collapses to `(start, start)` (audit L4). -/
def clipInterval (start end_ now : Int) : Int × Int :=
  (start, max start (min end_ now))

theorem clipInterval_valid (start end_ now : Int) :
    (clipInterval start end_ now).1 ≤ (clipInterval start end_ now).2 ∧
    (start ≤ now → start ≤ end_ → (clipInterval start end_ now).2 ≤ now) ∧
    (now ≤ start → (clipInterval start end_ now).1 = (clipInterval start end_ now).2) ∧
    (end_ < start → (clipInterval start end_ now).2 = start) := by
  unfold clipInterval
  refine ⟨?_, ?_, ?_, ?_⟩ <;> simp only [Int.max_def, Int.min_def] <;> split <;> split <;> omega

/-- Abstract 5-hour block state over flat nanosecond timestamps. -/
structure BlockAcc where
  start : Int
  last  : Int
  cost  : Nat
  deriving DecidableEq, Repr

structure BlockEvent where
  ts   : Int
  cost : Nat
  deriving DecidableEq, Repr

/-- Floor a flat nanosecond timestamp to its UTC hour boundary. -/
def floorHourNs (t : Int) : Int :=
  t - (t % ONE_HOUR_NS)

/-- Single-event transition of 5-hour block replay. -/
def stepBlock (closed : List BlockAcc) (cur : Option BlockAcc) (ev : BlockEvent) :
    List BlockAcc × Option BlockAcc :=
  match cur with
  | none =>
    (closed, some { start := floorHourNs ev.ts, last := ev.ts, cost := ev.cost })
  | some b =>
    if b.start + FIVE_HOURS_NS ≤ ev.ts ∨ b.last + FIVE_HOURS_NS ≤ ev.ts then
      (closed ++ [b], some { start := floorHourNs ev.ts, last := ev.ts, cost := ev.cost })
    else
      (closed, some { start := b.start, last := ev.ts, cost := b.cost + ev.cost })

/-- Replay a sorted list of events from an initial `(closed, cur)` block state. -/
def replayBlocks (closed : List BlockAcc) (cur : Option BlockAcc) :
    List BlockEvent → List BlockAcc × Option BlockAcc
  | [] => (closed, cur)
  | ev :: rest =>
    let (closed', cur') := stepBlock closed cur ev
    replayBlocks closed' cur' rest

private theorem replayBlocks_prefix_append (pre closed : List BlockAcc)
    (cur : Option BlockAcc) (evs : List BlockEvent) :
    replayBlocks (pre ++ closed) cur evs =
      let (c, o) := replayBlocks closed cur evs
      (pre ++ c, o) := by
  induction evs generalizing closed cur with
  | nil => simp [replayBlocks]
  | cons ev rest ih =>
    simp only [replayBlocks]
    cases cur with
    | none =>
      simp only [stepBlock]
      exact ih closed (some { start := floorHourNs ev.ts, last := ev.ts, cost := ev.cost })
    | some b =>
      simp only [stepBlock]
      split
      · rw [List.append_assoc]
        exact ih (closed ++ [b])
          (some { start := floorHourNs ev.ts, last := ev.ts, cost := ev.cost })
      · exact ih closed
          (some { start := b.start, last := ev.ts, cost := b.cost + ev.cost })

/-- Regenerative 5-hour quiet-gap theorem (I3 / TM1):
if a sorted suffix `ev :: rest` begins at least 5 hours after the last event of
any prior open block `b`, then replaying `ev :: rest` from `some b` produces
the exact same post-gap blocks as replaying `ev :: rest` from a cold empty
prefix (`none`), with `b` simply closed beforehand. -/
theorem replayBlocks_regenerative_reset (b : BlockAcc) (ev : BlockEvent)
    (rest : List BlockEvent) (hGap : b.last + FIVE_HOURS_NS ≤ ev.ts) :
    replayBlocks [] (some b) (ev :: rest) =
      let (c, o) := replayBlocks [] none (ev :: rest)
      (b :: c, o) := by
  have hcond : b.start + FIVE_HOURS_NS ≤ ev.ts ∨ b.last + FIVE_HOURS_NS ≤ ev.ts :=
    Or.inr hGap
  simp only [replayBlocks, stepBlock, hcond, ite_true, List.nil_append]
  have h := replayBlocks_prefix_append [b] []
    (some { start := floorHourNs ev.ts, last := ev.ts, cost := ev.cost }) rest
  simpa using h

/-- Coverage eligibility & quality separation (I4). -/
inductive Disposition where
  | current
  | historical
  deriving DecidableEq, Repr

inductive InputStatus where
  | fresh
  | stale
  | missing
  deriving DecidableEq, Repr

inductive CoverageQuality where
  | exact
  | partialCov
  | unavailable
  deriving DecidableEq, Repr

def admitInput (disp : Disposition) (st : InputStatus) : Bool :=
  match disp, st with
  | .current, .fresh => true
  | .current, .stale => false
  | .current, .missing => false
  | .historical, .fresh => true
  | .historical, .stale => true
  | .historical, .missing => false

theorem current_admits_only_fresh (st : InputStatus) :
    admitInput .current st = true ↔ st = .fresh := by
  cases st <;> simp [admitInput]

theorem missing_never_admitted (disp : Disposition) :
    admitInput disp .missing = false := by
  cases disp <;> rfl

/-- Cost quality inherits coverage and downgrades `exact` to `partialCov` when
any event is unpriced or estimated, while token quality stays independent. -/
def deriveCostQuality (baseCov : CoverageQuality) (unpriced estimated : Nat) :
    CoverageQuality :=
  match baseCov with
  | .unavailable => .unavailable
  | .partialCov  => .partialCov
  | .exact       => if unpriced > 0 ∨ estimated > 0 then .partialCov else .exact

theorem costQuality_downgrades_on_unpriced (baseCov : CoverageQuality)
    (u e : Nat) (hu : u > 0) :
    deriveCostQuality baseCov u e ≠ .exact := by
  cases baseCov <;> simp [deriveCostQuality, hu]

theorem costQuality_downgrades_on_estimated (baseCov : CoverageQuality)
    (u e : Nat) (he : e > 0) :
    deriveCostQuality baseCov u e ≠ .exact := by
  cases baseCov <;> simp [deriveCostQuality, he]

theorem costQuality_preserves_unavailable (u e : Nat) :
    deriveCostQuality .unavailable u e = .unavailable := by
  rfl

/-! ### 5. I1 / PF1 — Ticket fencing, high-water marks, rate revisions & rollback -/

/-- Per `(machine, epoch)` mark. `obs` is the last accepted `observed_through`
(a Historical `Stale` input may lower it); `freshObserved` is the high-water
cutoff of accepted `Fresh` inputs only (N4), valid when `hasFresh`. -/
structure HighWaterMark where
  hasMark       : Bool
  gen           : Nat
  obs           : Int
  hasFresh      : Bool
  freshObserved : Int
  deriving DecidableEq, Repr

def HighWaterMark.empty : HighWaterMark :=
  { hasMark := false, gen := 0, obs := 0, hasFresh := false, freshObserved := 0 }

/-- `rateBook` is an abstract content identity: two books are equal iff their
identities are equal (Odin `books_equal`). -/
structure PendingReq where
  serial   : Nat
  rateVer  : Nat
  rateBook : Nat
  deriving DecidableEq, Repr

structure PublishedBank (B : Type) where
  serial  : Nat
  rateVer : Nat
  payload : B
  deriving DecidableEq, Repr

def U64_MAX : Nat := 18446744073709551615

structure OwnerState (K B : Type) where
  initialized  : Bool
  exhausted    : Bool
  nextSerial   : Nat
  pending      : Option PendingReq
  published    : Option (PublishedBank B)
  marks        : K → HighWaterMark
  lastRateVer  : Nat
  lastRateBook : Nat

inductive OpResult where
  | ok
  | invalidState
  | staleTicket
  | rejected
  | invalidInput
  | invalidRate
  deriving DecidableEq, Repr

/-- `begin`: refuse after serial exhaustion, validate shapes (`valid`) and a
nonzero rate revision, supersede ANY live pending ticket (even one carrying a
lower revision or a different book -- revision ordering is enforced only at
`finish`), and allocate a strictly increasing nonzero serial. The last serial
`U64_MAX` is issued once and marks the owner exhausted. Failed `begin`
mutates nothing. -/
def beginOp (st : OwnerState K B) (rateVer rateBook : Nat) (valid : Bool) :
    OwnerState K B × Option Nat × OpResult :=
  if !st.initialized then
    (st, none, .invalidState)
  else if st.exhausted || !valid || rateVer == 0 then
    (st, none, .rejected)
  else
    let s := st.nextSerial + 1
    ({ st with
        nextSerial := s
        exhausted := decide (s = U64_MAX)
        pending := some { serial := s, rateVer := rateVer, rateBook := rateBook } },
     some s, .ok)

/-- `cancel`: consume only the matching pending ticket. -/
def cancelOp (st : OwnerState K B) (ticket : Nat) : OwnerState K B × OpResult :=
  if !st.initialized then
    (st, .invalidState)
  else
    match st.pending with
    | some p =>
      if p.serial == ticket then
        ({ st with pending := none }, .ok)
      else
        (st, .staleTicket)
    | none => (st, .staleTicket)

/-- Odin `mark_accepts` with the N4 fence: a `Fresh` input at a strictly
higher generation is compared against the Fresh-only cutoff when one exists,
otherwise against the last observed cutoff; equal generations (Fresh or
Stale) require identical bounds (`sameBounds`); lower generations reject;
strictly higher `Stale` generations are accepted. -/
def markAccepts (old : HighWaterMark) (st : InputStatus) (gen : Nat) (obs : Int)
    (sameBounds : Bool) : Bool :=
  match st with
  | .missing => true
  | .fresh =>
    gen > 0 &&
    (!old.hasMark ||
      (gen > old.gen &&
        obs ≥ (if old.hasFresh then old.freshObserved else old.obs)) ||
      (gen == old.gen && sameBounds))
  | .stale =>
    gen > 0 &&
    (!old.hasMark || gen > old.gen || (gen == old.gen && sameBounds))

/-- Odin new-mark construction: any non-missing accepted input sets generation
and last observed cutoff; only `Fresh` advances the Fresh high-water cutoff,
and it never lowers it (`max`). -/
def markUpdate (old : HighWaterMark) (st : InputStatus) (gen : Nat) (obs : Int) :
    HighWaterMark :=
  match st with
  | .missing => old
  | .fresh =>
    { hasMark := true, gen := gen, obs := obs, hasFresh := true,
      freshObserved := if old.hasFresh then max old.freshObserved obs else obs }
  | .stale =>
    { old with hasMark := true, gen := gen, obs := obs }

/-- `finish` on a successful build. The ticket is checked FIRST (a stale
ticket leaves the replacement pending ticket and every other field intact).
For the live ticket: a lower rate revision is `invalidInput` and an equal
revision with a changed book is `invalidRate`; both consume the ticket while
preserving published bank, marks and the last revision/book. Otherwise the
bank, marks, revision and book are published. -/
def finishOp (st : OwnerState K B) (ticket : Nat) (payload : B)
    (nextMarks : K → HighWaterMark) : OwnerState K B × OpResult :=
  if !st.initialized then
    (st, .invalidState)
  else
    match st.pending with
    | some p =>
      if p.serial == ticket then
        if p.rateVer < st.lastRateVer then
          ({ st with pending := none }, .invalidInput)
        else if p.rateVer == st.lastRateVer && p.rateBook != st.lastRateBook then
          ({ st with pending := none }, .invalidRate)
        else
          ({ st with
              pending := none
              published := some { serial := ticket, rateVer := p.rateVer, payload := payload }
              marks := nextMarks
              lastRateVer := p.rateVer
              lastRateBook := p.rateBook }, .ok)
      else
        (st, .staleTicket)
    | none => (st, .staleTicket)

/-- `finish` on any other terminal failure (validation, stop, NoData, overflow,
alloc): closes the matching ticket while preserving published bank, marks and
rate version. -/
def finishFailure (st : OwnerState K B) (ticket : Nat) : OwnerState K B × OpResult :=
  if !st.initialized then
    (st, .invalidState)
  else
    match st.pending with
    | some p =>
      if p.serial == ticket then
        ({ st with pending := none }, .rejected)
      else
        (st, .staleTicket)
    | none => (st, .staleTicket)

def destroyOp (_st : OwnerState K B) (emptyMarks : K → HighWaterMark) : OwnerState K B :=
  { initialized  := false
    exhausted    := false
    nextSerial   := 0
    pending      := none
    published    := none
    marks        := emptyMarks
    lastRateVer  := 0
    lastRateBook := 0 }

/-- Core ticket-fencing theorem (I1 / PF1):
a mismatched ticket can never publish or mutate state. -/
theorem finishOp_mismatched_cannot_publish (st : OwnerState K B)
    (ticket : Nat) (payload : B) (nextMarks : K → HighWaterMark)
    (hMis : ∀ p, st.pending = some p → p.serial ≠ ticket) :
    finishOp st ticket payload nextMarks =
      (st, if st.initialized then .staleTicket else .invalidState) := by
  unfold finishOp
  cases hinit : st.initialized with
  | false => simp
  | true =>
    simp only [Bool.not_true, Bool.false_eq_true, ite_false, ite_true]
    cases hpend : st.pending with
    | none => rfl
    | some p =>
      have hne : p.serial ≠ ticket := hMis p hpend
      have hbeq : (p.serial == ticket) = false := beq_false_of_ne hne
      simp [hbeq]

/-- Failed `begin` preserves both pending and published state untouched. -/
theorem beginOp_failed_preserves_state (st : OwnerState K B) (rateVer rateBook : Nat)
    (hFail : valid = false ∨ rateVer = 0 ∨ st.exhausted = true) :
    (beginOp st rateVer rateBook valid).1 = st := by
  unfold beginOp
  cases hinit : st.initialized with
  | false => simp
  | true =>
    simp only [Bool.not_true, Bool.false_eq_true, ite_false]
    rcases hFail with rfl | rfl | hex
    · simp
    · simp
    · simp [hex]

/-- Serial exhaustion: once the owner is exhausted `begin` refuses without
mutating anything, and the last issued serial `U64_MAX` exhausts the owner. -/
theorem beginOp_exhausted_refuses (st : OwnerState K B) (rv rb : Nat) (valid : Bool)
    (hinit : st.initialized = true) (hex : st.exhausted = true) :
    beginOp st rv rb valid = (st, none, .rejected) := by
  simp [beginOp, hinit, hex]

theorem beginOp_last_serial_exhausts (st : OwnerState K B) (rv rb : Nat)
    (hinit : st.initialized = true) (hex : st.exhausted = false) (hrv : rv ≠ 0)
    (hlast : st.nextSerial + 1 = U64_MAX) :
    (beginOp st rv rb true).1.exhausted = true := by
  have hrv' : (rv == 0) = false := by simpa using hrv
  simp [beginOp, hinit, hex, hrv', hlast]

/-- Superseding `begin`: starting B after A (whatever revision or book B
carries, including a LOWER revision or a changed book) strictly increases the
serial, replaces the live pending ticket and permanently prevents A from
committing or clearing B. -/
theorem superseded_ticket_cannot_publish (st0 : OwnerState K B)
    (rv1 rv2 rb1 rb2 : Nat) (payload : B) (nextMarks : K → HighWaterMark)
    (hinit : st0.initialized = true) (hex : st0.exhausted = false)
    (hroom : st0.nextSerial + 2 < U64_MAX)
    (hrv1 : rv1 ≠ 0) (hrv2 : rv2 ≠ 0) :
    let (st1, t1Opt, _) := beginOp st0 rv1 rb1 true
    let (st2, t2Opt, _) := beginOp st1 rv2 rb2 true
    ∃ t1 t2, t1Opt = some t1 ∧ t2Opt = some t2 ∧ t1 < t2 ∧
      st2.pending = some { serial := t2, rateVer := rv2, rateBook := rb2 } ∧
      finishOp st2 t1 payload nextMarks = (st2, .staleTicket) ∧
      finishFailure st2 t1 = (st2, .staleTicket) := by
  have h1z : (rv1 == 0) = false := by simpa using hrv1
  have h2z : (rv2 == 0) = false := by simpa using hrv2
  have hne1 : ¬ (st0.nextSerial + 1 = U64_MAX) := by omega
  simp only [beginOp, hinit, hex, h1z, h2z, hne1,
             Bool.not_true, Bool.false_eq_true, ite_false, decide_false, Bool.or_self]
  refine ⟨st0.nextSerial + 1, st0.nextSerial + 1 + 1, rfl, rfl, by omega, rfl, ?_, ?_⟩
  · unfold finishOp
    have hne : ((st0.nextSerial + 1 + 1) == (st0.nextSerial + 1)) = false := by simp
    simp [hne]
  · unfold finishFailure
    have hne : ((st0.nextSerial + 1 + 1) == (st0.nextSerial + 1)) = false := by simp
    simp [hne]

/-- Stale-ticket finish leaves the replacement ticket (and everything else)
intact; the replacement ticket can still finish afterwards. -/
theorem stale_finish_preserves_replacement (st : OwnerState K B) (p : PendingReq)
    (ticket : Nat) (payload : B) (nextMarks : K → HighWaterMark)
    (hinit : st.initialized = true) (hp : st.pending = some p) (hne : p.serial ≠ ticket) :
    (finishOp st ticket payload nextMarks).1.pending = some p := by
  have hb : (p.serial == ticket) = false := beq_false_of_ne hne
  simp [finishOp, hinit, hp, hb]

/-- Lower rate revision at finish: `invalidInput`, ticket consumed, published
bank / marks / last revision / last book preserved. -/
theorem finishOp_lower_rev_rejects (st : OwnerState K B) (p : PendingReq)
    (payload : B) (nextMarks : K → HighWaterMark)
    (hinit : st.initialized = true) (hp : st.pending = some p)
    (hlt : p.rateVer < st.lastRateVer) :
    finishOp st p.serial payload nextMarks = ({ st with pending := none }, .invalidInput) := by
  simp [finishOp, hinit, hp, hlt]

/-- Equal revision with a changed rate book: `invalidRate`, ticket consumed,
published state preserved. -/
theorem finishOp_equal_rev_changed_book_rejects (st : OwnerState K B) (p : PendingReq)
    (payload : B) (nextMarks : K → HighWaterMark)
    (hinit : st.initialized = true) (hp : st.pending = some p)
    (heq : p.rateVer = st.lastRateVer) (hbook : p.rateBook ≠ st.lastRateBook) :
    finishOp st p.serial payload nextMarks = ({ st with pending := none }, .invalidRate) := by
  have hb : (p.rateBook != st.lastRateBook) = true := by simpa using hbook
  simp [finishOp, hinit, hp, heq, hb]

/-- Equal revision with the identical book publishes. -/
theorem finishOp_equal_rev_same_book_publishes (st : OwnerState K B) (p : PendingReq)
    (payload : B) (nextMarks : K → HighWaterMark)
    (hinit : st.initialized = true) (hp : st.pending = some p)
    (heq : p.rateVer = st.lastRateVer) (hbook : p.rateBook = st.lastRateBook) :
    (finishOp st p.serial payload nextMarks).2 = .ok := by
  simp [finishOp, hinit, hp, heq, hbook]

/-- Cancelled ticket cannot publish. -/
theorem cancel_prevents_commit (st : OwnerState K B) (ticket : Nat)
    (payload : B) (nextMarks : K → HighWaterMark)
    (hinit : st.initialized = true) :
    let (st1, _) := cancelOp st ticket
    finishOp st1 ticket payload nextMarks = (st1, .staleTicket) := by
  unfold cancelOp
  simp only [hinit, Bool.not_true, Bool.false_eq_true, ite_false]
  cases hpend : st.pending with
  | none =>
    simp [finishOp, hinit, hpend]
  | some p =>
    by_cases heq : (p.serial == ticket) = true
    · simp [heq, finishOp]
    · simp [heq, finishOp, hinit, hpend]

/-- One-shot consumption: after any finish that matched the live ticket
(publish or rate rejection) a duplicate completion on the same ticket returns
`staleTicket` and cannot republish. -/
theorem finishOp_one_shot (st : OwnerState K B) (ticket : Nat)
    (p1 p2 : B) (m1 m2 : K → HighWaterMark) (hinit : st.initialized = true) :
    let (st1, _) := finishOp st ticket p1 m1
    finishOp st1 ticket p2 m2 = (st1, .staleTicket) := by
  unfold finishOp
  simp only [hinit, Bool.not_true, Bool.false_eq_true, ite_false]
  cases hpend : st.pending with
  | none => simp [hinit, hpend]
  | some p =>
    by_cases heq : (p.serial == ticket) = true
    · by_cases h1 : p.rateVer < st.lastRateVer
      · simp [heq, h1]
      · by_cases h2 : (p.rateVer == st.lastRateVer && p.rateBook != st.lastRateBook) = true
        · simp [heq, h1, h2]
        · simp [heq, h1, h2]
    · simp [heq, hinit, hpend]

/-- Any failed `finish` leaves the published bank, high-water marks and rate
version untouched, while closing a matching pending ticket. -/
theorem finishFailure_preserves_published (st : OwnerState K B) (ticket : Nat) :
    let (st1, _) := finishFailure st ticket
    st1.published = st.published ∧
      st1.marks = st.marks ∧
      st1.lastRateVer = st.lastRateVer := by
  unfold finishFailure
  cases st.initialized with
  | false => simp
  | true =>
    cases st.pending with
    | none => simp
    | some p =>
      by_cases heq : (p.serial == ticket) = true <;> simp [heq]

/-- Rate rejections at finish also preserve published bank, marks, last
revision and last book. -/
theorem finishOp_rate_reject_preserves (st : OwnerState K B) (ticket : Nat) (payload : B)
    (nextMarks : K → HighWaterMark)
    (hrej : (finishOp st ticket payload nextMarks).2 = .invalidInput ∨
            (finishOp st ticket payload nextMarks).2 = .invalidRate) :
    let st1 := (finishOp st ticket payload nextMarks).1
    st1.published = st.published ∧ st1.marks = st.marks ∧
      st1.lastRateVer = st.lastRateVer ∧ st1.lastRateBook = st.lastRateBook := by
  unfold finishOp at hrej ⊢
  cases hinit : st.initialized with
  | false => simp [hinit] at hrej
  | true =>
    simp only [hinit, Bool.not_true, Bool.false_eq_true, ite_false] at hrej ⊢
    cases hpend : st.pending with
    | none => simp [hpend] at hrej
    | some p =>
      simp only [hpend] at hrej ⊢
      by_cases heq : (p.serial == ticket) = true
      · by_cases h1 : p.rateVer < st.lastRateVer
        · simp [heq, h1]
        · by_cases h2 : (p.rateVer == st.lastRateVer && p.rateBook != st.lastRateBook) = true
          · simp [heq, h1, h2]
          · simp [heq, h1, h2] at hrej
      · simp [heq]

/-- Odin accepts mark transitions deterministically from the mark state; the
accepted update never decreases the generation, never lowers a Fresh-only
high-water cutoff (`freshObserved`, N4), and retains the prior mark across
`Missing`. -/
theorem markUpdate_monotone (old : HighWaterMark) (st : InputStatus)
    (gen : Nat) (obs : Int) (sb : Bool)
    (hAcc : markAccepts old st gen obs sb = true) :
    let nxt := markUpdate old st gen obs
    (st = .missing → nxt = old) ∧
    (old.hasMark = true → nxt.hasMark = true ∧ old.gen ≤ nxt.gen) ∧
    (old.hasFresh = true → nxt.hasFresh = true ∧ old.freshObserved ≤ nxt.freshObserved) := by
  cases st with
  | missing => simp [markUpdate]
  | fresh =>
    simp only [markAccepts, Bool.and_eq_true, Bool.or_eq_true, Bool.not_eq_true',
               decide_eq_true_eq, beq_iff_eq] at hAcc
    refine ⟨(fun h => by cases h), ?_, ?_⟩
    · intro hold
      simp only [hold, Bool.true_eq_false, false_or] at hAcc
      simp only [markUpdate, true_and]
      rcases hAcc.2 with ⟨hgt, _⟩ | ⟨heq, _⟩
      · omega
      · omega
    · intro hf
      simp only [markUpdate, hf, ite_true, true_and]
      exact Int.le_max_left _ _
  | stale =>
    simp only [markAccepts, Bool.and_eq_true, Bool.or_eq_true, Bool.not_eq_true',
               decide_eq_true_eq, beq_iff_eq] at hAcc
    refine ⟨(fun h => by cases h), ?_, ?_⟩
    · intro hold
      simp only [hold, Bool.true_eq_false, false_or] at hAcc
      simp only [markUpdate, true_and]
      rcases hAcc.2 with hgt | ⟨heq, _⟩
      · omega
      · omega
    · intro hf
      simp [markUpdate, hf]

/-- Sequence monotonicity: over ANY list of inputs each accepted in turn, the
Fresh-only high-water cutoff never decreases once set, and `hasFresh` never
clears. Rejected inputs leave the mark unchanged. -/
def stepMark (m : HighWaterMark) (x : InputStatus × Nat × Int × Bool) : HighWaterMark :=
  if markAccepts m x.1 x.2.1 x.2.2.1 x.2.2.2 then markUpdate m x.1 x.2.1 x.2.2.1 else m

theorem stepMark_fresh_monotone (m : HighWaterMark) (x : InputStatus × Nat × Int × Bool) :
    m.hasFresh = true →
      (stepMark m x).hasFresh = true ∧ m.freshObserved ≤ (stepMark m x).freshObserved := by
  intro hf
  unfold stepMark
  by_cases h : markAccepts m x.1 x.2.1 x.2.2.1 x.2.2.2 = true
  · simp only [h, ite_true]
    exact (markUpdate_monotone m x.1 x.2.1 x.2.2.1 x.2.2.2 h).2.2 hf
  · simp [h, hf]

theorem foldMark_fresh_monotone (xs : List (InputStatus × Nat × Int × Bool))
    (m : HighWaterMark) (hf : m.hasFresh = true) :
    (xs.foldl stepMark m).hasFresh = true ∧
      m.freshObserved ≤ (xs.foldl stepMark m).freshObserved := by
  induction xs generalizing m with
  | nil => simp [hf]
  | cons x rest ih =>
    obtain ⟨h1, h2⟩ := stepMark_fresh_monotone m x hf
    obtain ⟨h3, h4⟩ := ih (stepMark m x) h1
    exact ⟨h3, by simp only [List.foldl_cons]; omega⟩

/-- N4 fence: `Fresh(5,100) -> Stale(6,50) -> Fresh(7,60)` -- the final Fresh
input regresses the Fresh-only cutoff (60 < 100) and is rejected even though
the last observed cutoff (50) would have allowed it. -/
theorem n4_fence_example :
    let m0 := HighWaterMark.empty
    let m1 := markUpdate m0 .fresh 5 100
    let m2 := markUpdate m1 .stale 6 50
    markAccepts m1 .stale 6 50 false = true ∧
    markAccepts m2 .fresh 7 60 false = false ∧
    m2.freshObserved = 100 ∧ m2.obs = 50 := by
  decide

/-- Destroyed owner cannot publish through `finishOp` or open work via `beginOp`. -/
theorem destroyOp_prevents_publish (st : OwnerState K B)
    (emptyMarks : K → HighWaterMark) (ticket rateVer rateBook : Nat) (payload : B)
    (nextMarks : K → HighWaterMark) :
    let d := destroyOp st emptyMarks
    d.published = none ∧
    d.pending = none ∧
    finishOp d ticket payload nextMarks = (d, .invalidState) ∧
    beginOp d rateVer rateBook true = (d, none, .invalidState) := by
  simp [destroyOp, finishOp, beginOp]

end UsageSnapshot
