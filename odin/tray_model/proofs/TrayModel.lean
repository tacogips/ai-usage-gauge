/-!
Independent contracts for the tray_model package.

The rounding bounds hold for all natural numbers of seconds. The display
ranges additionally depend on which unit the tray selects.

These theorems state what the package is required to satisfy over naturals and
booleans. They do not import or restate the Odin implementation and are not a
refinement proof. Covered: countdown decomposition and ranges, generation
token rules, mask normalization, and the last-pie guard.
-/

namespace TrayModel

/-! ### Countdown text parts -/

def hoursMajor (s : Nat) : Nat := s / 3600
def hoursMinor (s : Nat) : Nat := (s % 3600) / 60
def daysMajor (s : Nat) : Nat := s / 86400
def daysMinor (s : Nat) : Nat := (s % 86400) / 3600

/-- The hour and minute parts floor the remaining time to a whole minute. -/
theorem hours_floor (s : Nat) :
    hoursMajor s * 3600 + hoursMinor s * 60 ≤ s ∧
    s < hoursMajor s * 3600 + hoursMinor s * 60 + 60 := by
  unfold hoursMajor hoursMinor
  omega

theorem hours_ranges (s : Nat) (h1 : 3600 ≤ s) (h2 : s < 86400) :
    1 ≤ hoursMajor s ∧ hoursMajor s ≤ 23 ∧ hoursMinor s < 60 := by
  unfold hoursMajor hoursMinor
  omega

/-- The day and hour parts floor the remaining time to a whole hour. -/
theorem days_floor (s : Nat) :
    daysMajor s * 86400 + daysMinor s * 3600 ≤ s ∧
    s < daysMajor s * 86400 + daysMinor s * 3600 + 3600 := by
  unfold daysMajor daysMinor
  omega

theorem days_ranges (s : Nat) (h : 86400 ≤ s) :
    1 ≤ daysMajor s ∧ daysMinor s < 24 := by
  unfold daysMajor daysMinor
  omega

theorem minutes_range (s : Nat) (h1 : 60 ≤ s) (h2 : s < 3600) :
    1 ≤ s / 60 ∧ s / 60 ≤ 59 := by
  omega

/-! ### Generation tokens -/

/-- Largest u64. -/
def genMax : Nat := 18446744073709551615

/-- A click is accepted only for the current generation. -/
def accepts (cur token : Nat) : Prop := token = cur

theorem stale_rejected (cur token : Nat) (h : token ≠ cur) : ¬ accepts cur token := by
  unfold accepts
  exact h

/-- After an accepted +1 change every earlier token, including the one just
used, is dead. -/
theorem old_tokens_dead (cur token : Nat) (h : token ≤ cur) : ¬ accepts (cur + 1) token := by
  unfold accepts
  omega

/-- A +1 operation is representable exactly when the current value is below
the maximum, so the exhausted case must be rejected before staging. -/
theorem plus_one_representable (cur : Nat) (h : cur < genMax) : cur + 1 ≤ genMax := by
  omega

theorem exhausted_not_representable (cur : Nat) (h : cur = genMax) : ¬ cur + 1 ≤ genMax := by
  omega

/-! ### Pie selection (abstract contract used by the Quint model) -/

/-- Toggle of chart `c` in a selection given as a membership predicate. -/
def toggle (sel : Nat → Bool) (c : Nat) : Nat → Bool :=
  fun i => if i = c then !(sel i) else sel i

theorem toggle_flips (sel : Nat → Bool) (c : Nat) : toggle sel c c = !(sel c) := by
  simp [toggle]

theorem toggle_others (sel : Nat → Bool) (c i : Nat) (h : i ≠ c) : toggle sel c i = sel i := by
  simp [toggle, h]

theorem toggle_involutive (sel : Nat → Bool) (c i : Nat) : toggle (toggle sel c) c i = sel i := by
  by_cases h : i = c
  · subst h
    simp [toggle]
  · simp [toggle, h]

/-- Count of accepted generations: a Quit or toggle advances by exactly one and
the result stays within the bound when the precondition holds. -/
theorem accepted_step_bounded (cur : Nat) (h : cur < genMax) : cur < cur + 1 ∧ cur + 1 ≤ genMax := by
  omega

/-! ### Chart masks -/

/-- A mask is a membership predicate over chart bit positions 0..11. -/
def stripLegacy (m : Nat → Bool) : Nat → Bool :=
  fun i => if i = 3 ∨ i = 6 then false else m i

theorem legacy_cleared (m : Nat → Bool) (i : Nat) (h : i = 3 ∨ i = 6) :
    stripLegacy m i = false := by
  unfold stripLegacy
  simp [h]

theorem strip_preserves (m : Nat → Bool) (i : Nat) (h3 : i ≠ 3) (h6 : i ≠ 6) :
    stripLegacy m i = m i := by
  unfold stripLegacy
  simp [h3, h6]

/-- A chart checkbox is enabled unless it is the only checked pie chart. -/
def pieEnabled (on : Bool) (checked : Nat) : Bool :=
  !(on && decide (checked ≤ 1))

theorem last_pie_disabled (checked : Nat) (h : checked ≤ 1) :
    pieEnabled true checked = false := by
  unfold pieEnabled
  simp [h]

theorem unchecked_pie_enabled (checked : Nat) : pieEnabled false checked = true := by
  unfold pieEnabled
  simp

theorem second_pie_enabled (checked : Nat) (h : 2 ≤ checked) :
    pieEnabled true checked = true := by
  unfold pieEnabled
  have : ¬ checked ≤ 1 := by omega
  simp [this]

/-! ### Status bar color classes (remaining percent, integer stand-in) -/

/-- Inclusive upper thresholds 15, 35 and 65. -/
def barClass (p : Nat) : Nat :=
  if p ≤ 15 then 0 else if p ≤ 35 then 1 else if p ≤ 65 then 2 else 3

theorem barClass_boundaries :
    barClass 15 = 0 ∧ barClass 16 = 1 ∧ barClass 35 = 1 ∧ barClass 36 = 2 ∧
    barClass 65 = 2 ∧ barClass 66 = 3 := by
  decide

/-! ### Borrowed UTC seconds -/

/-- Whole seconds until a reset: the second difference, minus one when the
reset's nanoseconds are below now's. -/
def borrowSecs (ds rn nn : Nat) : Nat := if rn < nn then ds - 1 else ds

/-- Equals the floor of the nanosecond difference divided by 10^9 (the
difference is truncated at zero, matching the zero floor for past instants). -/
theorem borrow_floor (ds rn nn : Nat) (hr : rn < 1000000000) (hn : nn < 1000000000) :
    (ds * 1000000000 + rn - nn) / 1000000000 = borrowSecs ds rn nn := by
  unfold borrowSecs
  split <;> omega

/-! ### Strip width -/

theorem item_width_bound (icon : Nat) (hi : icon ≤ 36) (len : Nat) (hl : len ≤ 21) :
    icon + 6 + 12 * len ≤ 294 := by
  omega

/-- Twelve items of at most 294 columns plus eleven 14 column gaps fit 3682. -/
theorem strip_width_bound (n s : Nat) (h1 : 1 ≤ n) (h2 : n ≤ 12) (hs : s ≤ n * 294) :
    s + (n - 1) * 14 ≤ 3682 := by
  omega

theorem strip_with_system_bound (n s : Nat) (h1 : 1 ≤ n) (h2 : n ≤ 12) (hs : s ≤ n * 294) :
    s + (n - 1) * 14 + 2 * (14 + 36 + 6 + 48) ≤ 3890 := by
  omega

/-! ### 2x2 RGBA8 reduction bounds -/

theorem downsample_alpha (a0 a1 a2 a3 : Nat)
    (h0 : a0 ≤ 255) (h1 : a1 ≤ 255) (h2 : a2 ≤ 255) (h3 : a3 ≤ 255) :
    a0 + a1 + a2 + a3 ≤ 1020 ∧ (a0 + a1 + a2 + a3 + 2) / 4 ≤ 255 ∧
    ((a0 + a1 + a2 + a3 + 2) / 4 = 0 ↔ a0 + a1 + a2 + a3 ≤ 1) := by
  omega

theorem downsample_weighted (c0 c1 c2 c3 a0 a1 a2 a3 : Nat)
    (hc0 : c0 ≤ 255) (hc1 : c1 ≤ 255) (hc2 : c2 ≤ 255) (hc3 : c3 ≤ 255)
    (ha0 : a0 ≤ 255) (ha1 : a1 ≤ 255) (ha2 : a2 ≤ 255) (ha3 : a3 ≤ 255) :
    c0 * a0 + c1 * a1 + c2 * a2 + c3 * a3 ≤ 255 * (a0 + a1 + a2 + a3) ∧
    c0 * a0 + c1 * a1 + c2 * a2 + c3 * a3 + (a0 + a1 + a2 + a3) / 2 ≤ 260610 := by
  have e0 : c0 * a0 ≤ 255 * a0 := Nat.mul_le_mul_right a0 hc0
  have e1 : c1 * a1 ≤ 255 * a1 := Nat.mul_le_mul_right a1 hc1
  have e2 : c2 * a2 ≤ 255 * a2 := Nat.mul_le_mul_right a2 hc2
  have e3 : c3 * a3 ≤ 255 * a3 := Nat.mul_le_mul_right a3 hc3
  omega

/-! ### Finite chart sets

A selection is a number below 4096 whose digit `i` in base 2 says whether the
chart with table index `i` (0..11) is selected. Membership is arithmetic, so the
specification does not use the bit operations of the Odin code. The mapping from
table index to the sparse hardware bits is checked by the differential oracle. -/

def memb (n i : Nat) : Bool := n / 2 ^ i % 2 == 1

/-- Number of set digits among the low `k` binary digits. -/
def cntB : Nat → Nat → Nat
  | 0, _ => 0
  | k + 1, n => n % 2 + cntB k (n / 2)

def cnt (n : Nat) : Nat := cntB 12 n

/-- An empty selection becomes the Budget chart (index 0). -/
def normSet (n : Nat) : Nat := if cnt n = 0 then 1 else n

/-- Symmetric difference with the singleton `{i}`. -/
def flipBit (n i : Nat) : Nat := n ^^^ 2 ^ i

/-- Digit `i` of the arithmetic membership test is the binary digit. -/
theorem memb_eq_testBit (n i : Nat) : memb n i = n.testBit i := by
  rw [Nat.testBit_eq_decide_div_mod_eq]
  unfold memb
  by_cases h : n / 2 ^ i % 2 = 1 <;> simp [h]

/-- A pie row is disabled only when it is the sole selected chart. -/
def pieEnabledN (n i : Nat) : Bool := !(memb n i && decide (cnt n ≤ 1))

def clickPie (n i : Nat) : Nat := if pieEnabledN n i then flipBit n i else n

/-- Bounded universal checks as Boolean evaluation (cheap for the kernel). -/
def allLt (k : Nat) (p : Nat → Bool) : Bool := (List.range k).all p

theorem allLt_spec (k : Nat) (p : Nat → Bool) (h : allLt k p = true) :
    ∀ n, n < k → p n = true := by
  intro n hn
  simp only [allLt, List.all_eq_true, List.mem_range] at h
  exact h n hn

/-- A Boolean test over `n < 4096` split in two levels of 64 (shallow recursion). -/
theorem forall4096 (p : Nat → Bool)
    (h : allLt 64 (fun a => allLt 64 (fun b => p (a * 64 + b))) = true) :
    ∀ n, n < 4096 → p n = true := by
  intro n hn
  have ha := allLt_spec 64 _ h (n / 64) (by omega)
  have hb := allLt_spec 64 _ ha (n % 64) (by omega)
  have e : n / 64 * 64 + n % 64 = n := by omega
  rw [e] at hb
  exact hb

/-- Boolean test over every chart index. -/
def allCharts (q : Nat → Bool) : Bool := allLt 12 q

/-- A selection below 4096 has at most 12 members, and only the empty one has none. -/
theorem cnt_range : ∀ n, n < 4096 → cnt n ≤ 12 ∧ (n ≠ 0 → 1 ≤ cnt n) := by
  intro n hn
  have h := forall4096 (fun n => Nat.ble (cnt n) 12 && (Nat.beq n 0 || Nat.ble 1 (cnt n)))
    (by decide +kernel) n hn
  simp only [Bool.and_eq_true, Bool.or_eq_true, Nat.ble_eq, Nat.beq_eq] at h
  exact ⟨h.1, fun h0 => h.2.resolve_left h0⟩

/-- A selection whose only member is chart `i` is the singleton `2 ^ i`. -/
theorem sole_member : ∀ n, n < 4096 → ∀ i, i < 12 → memb n i = true → cnt n ≤ 1 → n = 2 ^ i := by
  intro n hn i hi hm hc
  have h := forall4096 (fun n => !Nat.ble (cnt n) 1 || allCharts (fun i => !memb n i || Nat.beq n (2 ^ i)))
    (by decide +kernel) n hn
  have hb : Nat.ble (cnt n) 1 = true := Nat.ble_eq.mpr hc
  simp only [hb, Bool.not_true, Bool.false_or] at h
  have h2 := allLt_spec 12 _ h i hi
  simpa [hm] using h2

/-- A singleton contains its chart and counts one member. -/
theorem singleton_sole : ∀ i, i < 12 → memb (2 ^ i) i = true ∧ cnt (2 ^ i) ≤ 1 := by
  decide +kernel

theorem flipBit_lt (n i : Nat) (hn : n < 4096) (hi : i < 12) : flipBit n i < 4096 :=
  Nat.xor_lt_two_pow (n := 12) hn (Nat.pow_lt_pow_right (by omega) hi)

theorem flipBit_twice (n i : Nat) : flipBit (flipBit n i) i = n := by
  simp [flipBit, Nat.xor_assoc]

theorem norm_legal :
    ∀ n, n < 4096 → 1 ≤ cnt (normSet n) ∧ cnt (normSet n) ≤ 12 ∧ normSet n < 4096 := by
  intro n hn
  unfold normSet
  split
  · decide
  · exact ⟨by omega, (cnt_range n hn).1, hn⟩

theorem norm_keeps_nonempty : ∀ n, n < 4096 → 1 ≤ cnt n → normSet n = n := by
  intro n _ h
  have h0 : cnt n ≠ 0 := by omega
  simp [normSet, h0]

theorem norm_idempotent : ∀ n, n < 4096 → normSet (normSet n) = normSet n := by
  intro n hn
  have h := norm_legal n hn
  exact norm_keeps_nonempty _ h.2.2 h.1

theorem click_is_symmetric_difference :
    ∀ n, n < 4096 → ∀ i, i < 12 → pieEnabledN n i = true →
      flipBit n i < 4096 ∧ ∀ j, j < 12 → memb (flipBit n i) j = (memb n j != decide (j = i)) := by
  intro n hn i hi _
  refine ⟨?_, fun j _ => ?_⟩
  · have h2 : 2 ^ i < 2 ^ 12 := Nat.pow_lt_pow_right (by omega) hi
    exact Nat.xor_lt_two_pow (n := 12) hn h2
  · simp only [flipBit, memb_eq_testBit, Nat.testBit_xor, Nat.testBit_two_pow]
    by_cases hji : j = i
    · subst hji; cases n.testBit j <;> simp
    · have hij : ¬ i = j := fun h => hji h.symm
      cases n.testBit j <;> simp [hji, hij]

theorem click_preserves_bounds :
    ∀ n, n < 4096 → 1 ≤ cnt n → ∀ i, i < 12 →
      1 ≤ cnt (clickPie n i) ∧ cnt (clickPie n i) ≤ 12 ∧ clickPie n i < 4096 := by
  intro n hn h1 i hi
  unfold clickPie
  split
  · rename_i he
    have hlt := flipBit_lt n i hn hi
    refine ⟨(cnt_range _ hlt).2 fun h0 => ?_, (cnt_range _ hlt).1, hlt⟩
    have hn2 : n = 2 ^ i := by
      have h := flipBit_twice n i
      rw [h0] at h
      simpa [flipBit] using h.symm
    have hs := singleton_sole i hi
    rw [← hn2] at hs
    simp [pieEnabledN, hs.1, hs.2] at he
  · exact ⟨h1, (cnt_range n hn).1, hn⟩

theorem rejected_click_keeps_state :
    ∀ n, n < 4096 → ∀ i, i < 12 → pieEnabledN n i = false → clickPie n i = n := by
  intro n _ i _ he
  simp [clickPie, he]

theorem rejected_iff_sole_selected :
    ∀ n, n < 4096 → ∀ i, i < 12 →
      (pieEnabledN n i = false ↔ (memb n i = true ∧ cnt n ≤ 1)) := by
  intro n _ i _
  simp [pieEnabledN]

/-- Two clicks on the same enabled chart restore the selection. -/
theorem click_twice_restores :
    ∀ n, n < 4096 → 1 ≤ cnt n → ∀ i, i < 12 → pieEnabledN n i = true →
      clickPie (clickPie n i) i = n := by
  intro n hn h1 i hi he
  have hc : clickPie n i = flipBit n i := by simp [clickPie, he]
  have he2 : pieEnabledN (flipBit n i) i = true := by
    cases hp : pieEnabledN (flipBit n i) i with
    | true => rfl
    | false =>
      simp only [pieEnabledN, Bool.not_eq_false', Bool.and_eq_true, decide_eq_true_eq] at hp
      have hs := sole_member _ (flipBit_lt n i hn hi) i hi hp.1 hp.2
      have h := flipBit_twice n i
      rw [hs] at h
      have h0 : n = 0 := by simpa [flipBit] using h.symm
      subst h0
      exact absurd h1 (by decide)
  rw [hc, clickPie, he2]
  simp [flipBit_twice]

/-! ### Accepted actions and tokens -/

def acceptClick (published : Bool) (inst gen tokI tokG : Nat) (enabled : Bool) : Bool :=
  published && (tokI == inst) && (tokG == gen) && enabled

/-- An action needs a live published state, the matching instance and
generation, and membership in the enabled set. -/
theorem accept_iff (published : Bool) (inst gen tokI tokG : Nat) (enabled : Bool) :
    acceptClick published inst gen tokI tokG enabled = true ↔
      (published = true ∧ tokI = inst ∧ tokG = gen ∧ enabled = true) := by
  unfold acceptClick
  simp [and_assoc]

theorem unpublished_never_accepts (inst gen tokI tokG : Nat) (enabled : Bool) :
    acceptClick false inst gen tokI tokG enabled = false := by
  simp [acceptClick]

/-- Next generation: absent at the maximum, never wrapping. -/
def nextGen (g : Nat) : Option Nat := if g < genMax then some (g + 1) else none

theorem nextGen_some (g g' : Nat) (h : nextGen g = some g') :
    g' = g + 1 ∧ g' ≤ genMax ∧ g < genMax := by
  by_cases hg : g < genMax
  · simp [nextGen, hg] at h
    omega
  · simp [nextGen, hg] at h

theorem nextGen_none_iff (g : Nat) : nextGen g = none ↔ genMax ≤ g := by
  constructor
  · intro h
    by_cases hg : g < genMax
    · simp [nextGen, hg] at h
    · omega
  · intro h
    have hg : ¬ g < genMax := by omega
    simp [nextGen, hg]

/-- A new generation never revives an older token. -/
theorem next_generation_kills_tokens (g g' tok : Nat) (h : nextGen g = some g') (ht : tok ≤ g) :
    ¬ accepts g' tok := by
  have := nextGen_some g g' h
  unfold accepts
  omega

/-! ### Dirty components -/

structure Proj where
  c0 : Nat
  c1 : Nat
  c2 : Nat
  c3 : Nat
  c4 : Nat
  c5 : Nat
  c6 : Nat
  c7 : Nat

def anyDirty (a b : Proj) : Bool :=
  a.c0 != b.c0 || a.c1 != b.c1 || a.c2 != b.c2 || a.c3 != b.c3 ||
  a.c4 != b.c4 || a.c5 != b.c5 || a.c6 != b.c6 || a.c7 != b.c7

/-- No dirty bit exactly when all eight projections are equal. -/
theorem no_dirty_iff_equal (a b : Proj) : anyDirty a b = false ↔ a = b := by
  cases a
  cases b
  first
    | (simp [anyDirty, Proj.mk.injEq, and_assoc]; done)
    | (simp [anyDirty, Proj.mk.injEq]; omega)

def genAfter (g : Nat) (a b : Proj) : Nat := if anyDirty a b then g + 1 else g

theorem unchanged_keeps_generation (g : Nat) (a b : Proj) (h : a = b) : genAfter g a b = g := by
  have hd : anyDirty a b = false := (no_dirty_iff_equal a b).mpr h
  simp [genAfter, hd]

theorem changed_advances_generation (g : Nat) (a b : Proj) (h : a ≠ b) : genAfter g a b = g + 1 := by
  have hd : anyDirty a b ≠ false := fun hh => h ((no_dirty_iff_equal a b).mp hh)
  have ht : anyDirty a b = true := by
    cases hv : anyDirty a b
    · exact absurd hv hd
    · rfl
  simp [genAfter, ht]

/-! ### Title rounding (half to even) and summary cents -/

/-- Rounds `q + r/d` for `r < d`: nearest, ties to the even neighbour. -/
def roundHE (q r d : Nat) : Nat :=
  if 2 * r < d then q else if d < 2 * r then q + 1 else if q % 2 = 0 then q else q + 1

theorem roundHE_nearest (q r d : Nat) (_hr : r < d) :
    (roundHE q r d = q ∧ 2 * r ≤ d) ∨ (roundHE q r d = q + 1 ∧ d ≤ 2 * r) := by
  unfold roundHE
  split
  · left
    exact ⟨rfl, by omega⟩
  · split
    · right
      exact ⟨rfl, by omega⟩
    · split
      · left
        exact ⟨rfl, by omega⟩
      · right
        exact ⟨rfl, by omega⟩

theorem roundHE_below (q r d : Nat) (h : 2 * r < d) : roundHE q r d = q := by
  simp [roundHE, h]

theorem roundHE_above (q r d : Nat) (h : d < 2 * r) : roundHE q r d = q + 1 := by
  have h1 : ¬ 2 * r < d := by omega
  simp [roundHE, h1, h]

theorem roundHE_tie_even (q r d : Nat) (h : 2 * r = d) : roundHE q r d % 2 = 0 := by
  unfold roundHE
  split
  · omega
  · split
    · omega
    · split
      · omega
      · omega

/-- Euclidean division facts the rounding relies on: `m = d*q + r`, `r < d`. -/
theorem div_decomposition (m d : Nat) (hd : 0 < d) :
    d * (m / d) + m % d = m ∧ m % d < d := by
  have h1 := Nat.div_add_mod m d
  have h2 := Nat.mod_lt m hd
  omega

/-- The unsigned title amount: round `m / 10^scale` half to even. -/
def titleQ (m scaleDiv : Nat) : Nat := roundHE (m / scaleDiv) (m % scaleDiv) scaleDiv

/-- Cents of the summary: floor of `100 * m / d`. -/
def centsQ (m scaleDiv : Nat) : Nat := m * 100 / scaleDiv

theorem cents_bounds (m d : Nat) (hd : 0 < d) :
    d * (m * 100 / d) ≤ m * 100 ∧ m * 100 < d * (m * 100 / d) + d := by
  have h1 := Nat.div_add_mod (m * 100) d
  have h2 := Nat.mod_lt (m * 100) hd
  omega

/-- Whole and two-digit parts reconstruct the cents exactly. -/
theorem cents_digits (q : Nat) : (q / 100) * 100 + q % 100 = q ∧ q % 100 < 100 := by
  omega

def showMinus (neg : Bool) (q : Nat) : Bool := neg && q != 0

theorem showMinus_iff (neg : Bool) (q : Nat) : showMinus neg q = true ↔ (neg = true ∧ q ≠ 0) := by
  simp [showMinus]

/-! ### Budget classification (exact, before conversion to binary64) -/

inductive Frac where
  | absent
  | zero
  | one
  | ratio (n d : Nat)
  deriving DecidableEq

/-- Spend `sm / 10^ss` against budget `bm / 10^bs`. -/
def classify (sneg : Bool) (sm ss bm bs : Nat) : Frac :=
  if bm = 0 then Frac.absent
  else if sneg = true ∨ sm = 0 then Frac.zero
  else if bm * 10 ^ ss ≤ sm * 10 ^ bs then Frac.one
  else Frac.ratio (sm * 10 ^ bs) (bm * 10 ^ ss)

theorem classify_absent (sneg : Bool) (sm ss bs : Nat) :
    classify sneg sm ss 0 bs = Frac.absent := by
  simp [classify]

theorem classify_zero (sneg : Bool) (sm ss bm bs : Nat) (hb : bm ≠ 0)
    (h : sneg = true ∨ sm = 0) : classify sneg sm ss bm bs = Frac.zero := by
  simp [classify, hb, h]

theorem classify_saturates (sneg : Bool) (sm ss bm bs : Nat) (hb : bm ≠ 0)
    (hp : ¬ (sneg = true ∨ sm = 0)) (hge : bm * 10 ^ ss ≤ sm * 10 ^ bs) :
    classify sneg sm ss bm bs = Frac.one := by
  simp [classify, hb, hp, hge]

theorem classify_interior (sneg : Bool) (sm ss bm bs n d : Nat)
    (h : classify sneg sm ss bm bs = Frac.ratio n d) :
    0 < n ∧ n < d ∧ sm * 10 ^ bs * d = bm * 10 ^ ss * n := by
  by_cases h1 : bm = 0
  · simp [classify, h1] at h
  · by_cases h2 : sneg = true ∨ sm = 0
    · simp [classify, h1, h2] at h
    · by_cases h3 : bm * 10 ^ ss ≤ sm * 10 ^ bs
      · simp [classify, h1, h2, h3] at h
      · simp [classify, h1, h2, h3] at h
        obtain ⟨hn, hd⟩ := h
        subst hn
        subst hd
        have hsm : sm ≠ 0 := fun hz => h2 (Or.inr hz)
        have hp : 0 < 10 ^ bs := by
          first
            | exact Nat.pos_pow_of_pos _ (by decide)
            | exact Nat.pow_pos (by decide)
            | (apply Nat.pos_of_ne_zero; simp)
        refine ⟨Nat.mul_pos (Nat.pos_of_ne_zero hsm) hp, Nat.lt_of_not_le h3, ?_⟩
        exact Nat.mul_comm _ _

/-! ### Finite binary64 against the thresholds 15, 35, 65 -/

/-- `m * 2^e ≤ t` decided without rounding. -/
def leThr (m : Nat) (e : Int) (t : Nat) : Bool :=
  if 0 ≤ e then decide (m * 2 ^ e.toNat ≤ t) else decide (m ≤ t * 2 ^ (-e).toNat)

theorem leThr_endpoint (t : Nat) : leThr t 0 t = true := by
  simp [leThr]

theorem leThr_mono (m : Nat) (e : Int) (t t' : Nat) (h : t ≤ t') (hl : leThr m e t = true) :
    leThr m e t' = true := by
  by_cases he : 0 ≤ e
  · simp [leThr, he] at hl ⊢
    exact Nat.le_trans hl h
  · simp [leThr, he] at hl ⊢
    exact Nat.le_trans hl (Nat.mul_le_mul_right _ h)

/-- Color class of a decoded remaining value `m * 2^e` (nonnegative):
class 0 up to and including 15, then 35, then 65, then above. -/
def classOf (m : Nat) (e : Int) : Nat :=
  if leThr m e 15 then 0 else if leThr m e 35 then 1 else if leThr m e 65 then 2 else 3

theorem classOf_zero_iff (m : Nat) (e : Int) : classOf m e = 0 ↔ leThr m e 15 = true := by
  cases h1 : leThr m e 15 <;> cases h2 : leThr m e 35 <;> cases h3 : leThr m e 65 <;>
    simp [classOf, h1, h2, h3]

theorem classOf_one_iff (m : Nat) (e : Int) :
    classOf m e = 1 ↔ (leThr m e 15 = false ∧ leThr m e 35 = true) := by
  cases h1 : leThr m e 15 <;> cases h2 : leThr m e 35 <;> cases h3 : leThr m e 65 <;>
    simp [classOf, h1, h2, h3]

theorem classOf_two_iff (m : Nat) (e : Int) :
    classOf m e = 2 ↔ (leThr m e 35 = false ∧ leThr m e 65 = true) := by
  have h15 := leThr_mono m e 15 35 (by decide)
  have h35 := leThr_mono m e 35 65 (by decide)
  cases h1 : leThr m e 15 <;> cases h2 : leThr m e 35 <;> cases h3 : leThr m e 65 <;>
    simp [classOf, h1, h2, h3] at h15 h35 ⊢

theorem classOf_three_iff (m : Nat) (e : Int) : classOf m e = 3 ↔ leThr m e 65 = false := by
  have h15 := leThr_mono m e 15 35 (by decide)
  have h35 := leThr_mono m e 35 65 (by decide)
  cases h1 : leThr m e 15 <;> cases h2 : leThr m e 35 <;> cases h3 : leThr m e 65 <;>
    simp [classOf, h1, h2, h3] at h15 h35 ⊢

/-- Decoding of the IEEE binary64 bit pattern as `M * 2^e`. -/
def decodeM (bits : Nat) : Nat :=
  if bits / 2 ^ 52 % 2048 = 0 then bits % 2 ^ 52 else bits % 2 ^ 52 + 2 ^ 52

def decodeE (bits : Nat) : Int :=
  (if bits / 2 ^ 52 % 2048 = 0 then (1 : Int) else Int.ofNat (bits / 2 ^ 52 % 2048)) - 1075

def signBit (bits : Nat) : Bool := bits / 2 ^ 63 % 2 == 1

/-- Class of a finite remaining value given by its bits. Negative values and
negative zero clamp to zero and so fall in the lowest class. -/
def expField (bits : Nat) : Nat := bits / 2 ^ 52 % 2048

/-- Infinities and NaNs (all-ones exponent field) fall in the lowest class,
matching `bar_color`, which maps every non-finite value to zero. -/
def colorOfBits (bits : Nat) : Nat :=
  if signBit bits || expField bits == 2047 then 0 else classOf (decodeM bits) (decodeE bits)

theorem negative_is_lowest (bits : Nat) (h : signBit bits = true) : colorOfBits bits = 0 := by
  simp [colorOfBits, h]

theorem nonfinite_is_lowest (bits : Nat) (h : expField bits = 2047) : colorOfBits bits = 0 := by
  simp [colorOfBits, h]

/-- `+Inf`, `-Inf`, a quiet NaN, a signalling NaN and a negative NaN. -/
theorem nonfinite_witnesses :
    colorOfBits 0x7FF0000000000000 = 0 ∧ colorOfBits 0xFFF0000000000000 = 0 ∧
    colorOfBits 0x7FF8000000000000 = 0 ∧ colorOfBits 0x7FF0000000000001 = 0 ∧
    colorOfBits 0xFFF8000000000000 = 0 := by
  decide +kernel

/-- Both neighbours of each threshold. 15.0, 35.0, 65.0 are `0x402E...`,
`0x4041800000000000`, `0x4050400000000000` and the adjacent binary64 values
on both sides are checked. -/
theorem threshold_neighbours :
    colorOfBits 0x402E000000000000 = 0 ∧ colorOfBits 0x402E000000000001 = 1 ∧
    colorOfBits 0x402DFFFFFFFFFFFF = 0 ∧
    colorOfBits 0x4041800000000000 = 1 ∧ colorOfBits 0x4041800000000001 = 2 ∧
    colorOfBits 0x40417FFFFFFFFFFF = 1 ∧
    colorOfBits 0x4050400000000000 = 2 ∧ colorOfBits 0x4050400000000001 = 3 ∧
    colorOfBits 0x40503FFFFFFFFFFF = 2 := by
  decide +kernel

/-! ### Borrowed seconds with full integers -/

/-- Whole seconds until a reset (instants are seconds and nanoseconds). -/
def secsUntil (rs : Int) (rn : Nat) (ns : Int) (nn : Nat) : Int :=
  if rs < ns ∨ (rs = ns ∧ rn ≤ nn) then 0 else (rs - ns) - (if rn < nn then 1 else 0)

theorem secsUntil_floor (rs : Int) (rn : Nat) (ns : Int) (nn : Nat)
    (hr : rn < 1000000000) (hn : nn < 1000000000)
    (hf : ¬ (rs < ns ∨ (rs = ns ∧ rn ≤ nn))) :
    secsUntil rs rn ns nn = ((rs - ns) * 1000000000 + (rn : Int) - (nn : Int)) / 1000000000 := by
  unfold secsUntil
  rw [ite_eq_right hf]
  split <;> omega

theorem secsUntil_past (rs : Int) (rn : Nat) (ns : Int) (nn : Nat)
    (h : rs < ns ∨ (rs = ns ∧ rn ≤ nn)) : secsUntil rs rn ns nn = 0 := by
  simp [secsUntil, h]

/-! ### Countdown partitions on whole seconds -/

def cdKindN (n : Nat) : Nat :=
  if n = 0 then 0 else if n < 60 then 1 else if n < 3600 then 2 else if n < 86400 then 3 else 4

def cdMajorN (n : Nat) : Nat :=
  if n < 60 then 0 else if n < 3600 then n / 60 else if n < 86400 then n / 3600 else n / 86400

def cdMinorN (n : Nat) : Nat :=
  if n < 3600 then 0 else if n < 86400 then n % 3600 / 60 else n % 86400 / 3600

theorem cd_minutes (n : Nat) (h1 : 60 ≤ n) (h2 : n < 3600) :
    cdKindN n = 2 ∧ cdMajorN n = n / 60 ∧ cdMinorN n = 0 := by
  have a : ¬ n < 60 := by omega
  have b : n ≠ 0 := by omega
  simp [cdKindN, cdMajorN, cdMinorN, a, b, h2]

theorem cd_hours (n : Nat) (h1 : 3600 ≤ n) (h2 : n < 86400) :
    cdKindN n = 3 ∧ cdMajorN n = hoursMajor n ∧ cdMinorN n = hoursMinor n := by
  have a : ¬ n < 60 := by omega
  have b : n ≠ 0 := by omega
  have c : ¬ n < 3600 := by omega
  simp [cdKindN, cdMajorN, cdMinorN, hoursMajor, hoursMinor, a, b, c, h2]

theorem cd_days (n : Nat) (h : 86400 ≤ n) :
    cdKindN n = 4 ∧ cdMajorN n = daysMajor n ∧ cdMinorN n = daysMinor n := by
  have a : ¬ n < 60 := by omega
  have b : n ≠ 0 := by omega
  have c : ¬ n < 3600 := by omega
  have d : ¬ n < 86400 := by omega
  simp [cdKindN, cdMajorN, cdMinorN, daysMajor, daysMinor, a, b, c, d]

/-! ### Strip buffer bounds -/

/-- The last byte of the 2x strip: every pixel's four bytes lie inside the
`w * 36 * 4` buffer. -/
theorem strip2_last_byte (w y x : Nat) (hy : y < 36) (hx : x < w) :
    (y * w + x) * 4 + 3 < w * 36 * 4 := by
  have h : y * w ≤ 35 * w := Nat.mul_le_mul_right w (by omega)
  omega

/-- The 1x strip is half as wide and half as tall: `w1 * 18 * 4` bytes. -/
theorem strip1_last_byte (w1 y x : Nat) (hy : y < 18) (hx : x < w1) :
    (y * w1 + x) * 4 + 3 < w1 * 18 * 4 := by
  have h : y * w1 ≤ 17 * w1 := Nat.mul_le_mul_right w1 (by omega)
  omega

theorem strip_buffers_fit_fixed_arrays (w : Nat) (h : w ≤ 3890) :
    w * 36 * 4 ≤ 3890 * 36 * 4 ∧ w * 36 ≤ 3890 * 36 := by
  omega

/-! ### 2x2 reduction as executable decisions -/

def alphaSum (a0 a1 a2 a3 : Nat) : Nat := a0 + a1 + a2 + a3

def alphaOut (a0 a1 a2 a3 : Nat) : Nat := (alphaSum a0 a1 a2 a3 + 2) / 4

def chanOut (c0 c1 c2 c3 a0 a1 a2 a3 : Nat) : Nat :=
  if alphaOut a0 a1 a2 a3 = 0 then 0
  else (c0 * a0 + c1 * a1 + c2 * a2 + c3 * a3 + alphaSum a0 a1 a2 a3 / 2) / alphaSum a0 a1 a2 a3

theorem transparent_is_black (c0 c1 c2 c3 a0 a1 a2 a3 : Nat) (h : alphaOut a0 a1 a2 a3 = 0) :
    chanOut c0 c1 c2 c3 a0 a1 a2 a3 = 0 := by
  simp [chanOut, h]

theorem alphaOut_bounds (a0 a1 a2 a3 : Nat)
    (h0 : a0 ≤ 255) (h1 : a1 ≤ 255) (h2 : a2 ≤ 255) (h3 : a3 ≤ 255) :
    alphaSum a0 a1 a2 a3 < 1021 ∧ alphaOut a0 a1 a2 a3 ≤ 255 := by
  unfold alphaOut alphaSum
  omega

/-- Every intermediate of a channel fits unsigned 32 bits, and the output
is a byte. -/
theorem chanOut_bounds (c0 c1 c2 c3 a0 a1 a2 a3 : Nat)
    (hc0 : c0 ≤ 255) (hc1 : c1 ≤ 255) (hc2 : c2 ≤ 255) (hc3 : c3 ≤ 255)
    (ha0 : a0 ≤ 255) (ha1 : a1 ≤ 255) (ha2 : a2 ≤ 255) (ha3 : a3 ≤ 255) :
    c0 * a0 + c1 * a1 + c2 * a2 + c3 * a3 + alphaSum a0 a1 a2 a3 / 2 < 4294967296 ∧
    chanOut c0 c1 c2 c3 a0 a1 a2 a3 ≤ 255 := by
  have w := downsample_weighted c0 c1 c2 c3 a0 a1 a2 a3 hc0 hc1 hc2 hc3 ha0 ha1 ha2 ha3
  refine ⟨(by unfold alphaSum; omega), ?_⟩
  unfold chanOut
  split
  · omega
  · rename_i hne
    have hS : 0 < alphaSum a0 a1 a2 a3 := by
      unfold alphaOut alphaSum at hne
      unfold alphaSum
      omega
    have hlt : c0 * a0 + c1 * a1 + c2 * a2 + c3 * a3 + alphaSum a0 a1 a2 a3 / 2 <
        alphaSum a0 a1 a2 a3 * 256 := by
      unfold alphaSum at hS ⊢
      omega
    exact Nat.le_of_lt_succ (Nat.div_lt_of_lt_mul hlt)

/-! ### `budget_fraction`: exact ratio to binary64, nearest even

Mirrors `budget_fraction` in `numeric.odin` for `0 < n < d < 2^192` (the U192
numerator and denominator of `spend / budget`). The proof chain is
(1) the doubling loop leaves `d ≤ n' < 2d` with `n' = n * 2^s`;
(2) the 52 long-division steps compute `(r * 2^52) / d` and `(r * 2^52) % d`;
(3) the rounding step is round-to-nearest, ties to even, on `X / d`;
(4) the packed bits are finite, positive and at most `1.0`. -/

/-- Doublings until `d ≤ n`, tail recursive (one call per step, cheap for the kernel):
the scaled numerator and the shift count starting from `s`. -/
def normGo (d : Nat) : Nat → Nat → Nat → Nat × Nat
  | 0, n, s => (n, s)
  | fuel + 1, n, s => if n < d then normGo d fuel (2 * n) (s + 1) else (n, s)

def normShift (d fuel n : Nat) : Nat × Nat := normGo d fuel n 0

theorem normGo_spec (d : Nat) : ∀ fuel n s, 0 < n → n < 2 * d → d ≤ n * 2 ^ fuel →
    ∃ k, k ≤ fuel ∧ (normGo d fuel n s).2 = s + k ∧ (normGo d fuel n s).1 = n * 2 ^ k ∧
      d ≤ (normGo d fuel n s).1 ∧ (normGo d fuel n s).1 < 2 * d := by
  intro fuel
  induction fuel with
  | zero =>
    intro n s h0 h1 h2
    have h2' : d ≤ n := by simpa using h2
    exact ⟨0, Nat.le_refl _, by simp [normGo], by simp [normGo], by simp [normGo]; omega,
      by simp [normGo]; omega⟩
  | succ f ih =>
    intro n s h0 h1 h2
    by_cases hn : n < d
    · have e : 2 * n * 2 ^ f = n * 2 ^ (f + 1) := by
        rw [Nat.pow_succ]; simp [Nat.mul_comm, Nat.mul_assoc]
      obtain ⟨k, hk, a, b, c, e2⟩ := ih (2 * n) (s + 1) (by omega) (by omega) (by rw [e]; exact h2)
      refine ⟨k + 1, by omega, ?_, ?_, ?_, ?_⟩ <;> simp only [normGo, hn, ↓reduceIte]
      · omega
      · rw [b, Nat.pow_succ]; simp [Nat.mul_comm, Nat.mul_assoc]
      · exact c
      · exact e2
    · refine ⟨0, by omega, ?_, ?_, ?_, ?_⟩ <;> simp only [normGo, hn, ↓reduceIte, Nat.pow_zero, Nat.mul_one, Nat.add_zero] <;> omega

theorem normGo_ge (d : Nat) : ∀ fuel n s, s ≤ (normGo d fuel n s).2 := by
  intro fuel
  induction fuel with
  | zero => intro n s; simp [normGo]
  | succ f ih =>
    intro n s
    by_cases hn : n < d
    · simp only [normGo, hn, ↓reduceIte]
      have := ih (2 * n) (s + 1)
      omega
    · simp [normGo, hn]

theorem normShift_pos (d fuel n : Nat) (hn : n < d) : 1 ≤ (normShift d (fuel + 1) n).2 := by
  unfold normShift
  simp only [normGo, hn, ↓reduceIte]
  have := normGo_ge d fuel (2 * n) 1
  omega

/-- `k` restoring-division steps on remainder `r` and quotient bits `q`. -/
def divStep (d : Nat) : Nat → Nat → Nat → Nat × Nat
  | 0, r, q => (r, q)
  | k + 1, r, q =>
      if d ≤ 2 * r then divStep d k (2 * r - d) (2 * q + 1) else divStep d k (2 * r) (2 * q)

theorem divStep_spec (d : Nat) (hd : 0 < d) : ∀ k r q, r < d →
    divStep d k r q = (r * 2 ^ k % d, q * 2 ^ k + r * 2 ^ k / d) := by
  intro k
  induction k with
  | zero =>
    intro r q hr
    simp [divStep, Nat.mod_eq_of_lt hr, Nat.div_eq_of_lt hr]
  | succ k ih =>
    intro r q hr
    have e1 : r * 2 ^ (k + 1) = 2 * r * 2 ^ k := by
      rw [Nat.pow_succ]; simp [Nat.mul_comm, Nat.mul_assoc]
    have e2 : q * 2 ^ (k + 1) = 2 * q * 2 ^ k := by
      rw [Nat.pow_succ]; simp [Nat.mul_comm, Nat.mul_assoc]
    by_cases h : d ≤ 2 * r
    · simp only [divStep, h, ↓reduceIte]
      obtain ⟨t, ht⟩ : ∃ t, 2 * r = t + d := ⟨2 * r - d, by omega⟩
      have e4 : 2 * r - d = t := by omega
      rw [e4] at *
      rw [ih t (2 * q + 1) (by omega)]
      have e3 : 2 * r * 2 ^ k = t * 2 ^ k + 2 ^ k * d := by
        rw [ht, Nat.add_mul, Nat.mul_comm d (2 ^ k)]
      rw [e1, e2, e3, Nat.add_mul_mod_self_right, Nat.add_mul_div_right _ _ hd]
      simp only [Prod.mk.injEq, true_and]
      rw [Nat.add_mul, Nat.one_mul]
      omega
    · simp only [divStep, h, ↓reduceIte]
      rw [ih (2 * r) (2 * q) (by omega), e1, e2]

/-- Round to nearest, ties to even, of `X / d`. -/
def sigRound (d X : Nat) : Nat :=
  if d < 2 * (X % d) ∨ (2 * (X % d) = d ∧ X / d % 2 = 1) then X / d + 1 else X / d

/-- Facts about `q * d` in `Int` used by the rounding proofs. -/
theorem mul_facts (q d k : Nat) :
    (k ≤ q → (k : Int) * d ≤ (q : Int) * d) ∧
    (q + 1 ≤ k → (q : Int) * d + d ≤ (k : Int) * d) ∧
    (q + 2 ≤ k → (q : Int) * d + 2 * d ≤ (k : Int) * d) ∧
    (k + 1 ≤ q → (k : Int) * d + d ≤ (q : Int) * d) := by
  refine ⟨fun h => ?_, fun h => ?_, fun h => ?_, fun h => ?_⟩
  · exact_mod_cast Nat.mul_le_mul_right d h
  · have := Nat.mul_le_mul_right d h
    rw [Nat.add_mul, Nat.one_mul] at this
    exact_mod_cast this
  · have := Nat.mul_le_mul_right d h
    rw [Nat.add_mul] at this
    exact_mod_cast this
  · have := Nat.mul_le_mul_right d h
    rw [Nat.add_mul, Nat.one_mul] at this
    exact_mod_cast this

theorem sigRound_nearest (d X : Nat) (hd : 0 < d) (k : Nat) :
    ((sigRound d X : Nat) * d - X : Int).natAbs ≤ ((k : Int) * d - X).natAbs := by
  have hX := Nat.div_add_mod X d
  have hr : X % d < d := Nat.mod_lt X hd
  unfold sigRound
  generalize X / d = q at *
  generalize X % d = r at *
  rw [Nat.mul_comm] at hX
  have hX' : (q : Int) * d + r = X := by exact_mod_cast hX
  obtain ⟨m1, m2, m3, m4⟩ := mul_facts q d k
  by_cases hc : d < 2 * r ∨ (2 * r = d ∧ q % 2 = 1)
  · simp only [hc, ↓reduceIte]
    have e : ((q + 1 : Nat) : Int) * d = (q : Int) * d + d := by push_cast; rw [Int.add_mul, Int.one_mul]
    rw [e]
    rcases Nat.lt_or_ge k (q + 1) with hk | hk
    · have := m1 (by omega); omega
    · have := m2 hk; omega
  · simp only [hc, ↓reduceIte]
    rcases Nat.lt_or_ge k (q + 1) with hk | hk
    · rcases Nat.lt_or_ge k q with hk2 | hk2
      · have := m4 (by omega); omega
      · have : k = q := by omega
        subst this; omega
    · have := m2 hk; omega

theorem sigRound_tie_even (d X : Nat) (hd : 0 < d) (k : Nat) (hne : k ≠ sigRound d X)
    (heq : ((sigRound d X : Nat) * d - X : Int).natAbs = ((k : Int) * d - X).natAbs) :
    sigRound d X % 2 = 0 := by
  have hX := Nat.div_add_mod X d
  have hr : X % d < d := Nat.mod_lt X hd
  unfold sigRound at *
  generalize X / d = q at *
  generalize X % d = r at *
  rw [Nat.mul_comm] at hX
  have hX' : (q : Int) * d + r = X := by exact_mod_cast hX
  obtain ⟨m1, m2, m3, m4⟩ := mul_facts q d k
  by_cases hc : d < 2 * r ∨ (2 * r = d ∧ q % 2 = 1)
  · simp only [hc, ↓reduceIte] at hne heq ⊢
    have e : ((q + 1 : Nat) : Int) * d = (q : Int) * d + d := by push_cast; rw [Int.add_mul, Int.one_mul]
    rw [e] at heq
    rcases hc with hc | ⟨hc1, hc2⟩
    · rcases Nat.lt_or_ge k (q + 1) with hk | hk
      · have := m1 (by omega)
        have := mul_facts q d k
        by_cases hkq : k = q
        · subst hkq; omega
        · have := m4 (by omega); omega
      · have := m2 hk
        have h3 : k = q + 1 ∨ q + 2 ≤ k := by omega
        rcases h3 with h3 | h3
        · exact absurd h3 hne
        · have := m3 h3; omega
    · omega
  · simp only [hc, ↓reduceIte] at hne heq ⊢
    rcases Nat.lt_or_ge k (q + 1) with hk | hk
    · by_cases hkq : k = q
      · exact absurd hkq hne
      · have := m4 (by omega); omega
    · have := m2 hk
      by_cases hkq : k = q + 1
      · subst hkq
        have e : ((q + 1 : Nat) : Int) = (q : Int) + 1 := by push_cast; rfl
        rw [e, Int.add_mul, Int.one_mul] at heq
        omega
      · have := m3 (by omega); omega

/-- Rounding step on the division result `(remainder, quotient bits)`. -/
def bfRound (d : Nat) (rq : Nat × Nat) : Nat :=
  if d < 2 * rq.1 ∨ (2 * rq.1 = d ∧ (2 ^ 52 + rq.2) % 2 = 1) then 2 ^ 52 + rq.2 + 1
  else 2 ^ 52 + rq.2

/-- Significand (before carry) and shift count, mirroring the Odin loops. -/
def bfSig (n d : Nat) : Nat × Nat :=
  (bfRound d (divStep d 52 ((normShift d 192 n).1 - d) 0), (normShift d 192 n).2)

/-- Packed binary64 bits (sign 0) with carry renormalization. -/
def bfBits (n d : Nat) : Nat :=
  if (bfSig n d).1 = 2 ^ 53 then (1024 - (bfSig n d).2) * 2 ^ 52
  else (1023 - (bfSig n d).2) * 2 ^ 52 + (bfSig n d).1 % 2 ^ 52

/-- The clamped fraction: `spend <= 0 -> +0.0`, `spend >= budget -> 1.0`. -/
def bfFull (n d : Nat) : Nat :=
  if n = 0 then 0 else if d ≤ n then 0x3FF0000000000000 else bfBits n d

theorem normShift_facts (n d : Nat) (hn : 0 < n) (hnd : n < d) (hd : d < 2 ^ 192) :
    d ≤ (normShift d 192 n).1 ∧ (normShift d 192 n).1 < 2 * d ∧
    (normShift d 192 n).1 = n * 2 ^ (normShift d 192 n).2 ∧
    1 ≤ (normShift d 192 n).2 ∧ (normShift d 192 n).2 ≤ 192 := by
  have h192 : d ≤ n * 2 ^ 192 := by
    have h2 : d ≤ 2 ^ 192 := by omega
    calc d ≤ 2 ^ 192 := h2
      _ = 1 * 2 ^ 192 := by simp
      _ ≤ n * 2 ^ 192 := Nat.mul_le_mul_right _ hn
  obtain ⟨k, hk, a, b, c, e⟩ := normGo_spec d 192 n 0 hn (by omega) h192
  have hs : (normShift d 192 n).2 = k := by unfold normShift; omega
  have hp := normShift_pos d 191 n hnd
  have h1 : (normShift d 192 n).1 = n * 2 ^ k := by unfold normShift; exact b
  refine ⟨c, e, ?_, hp, ?_⟩
  · rw [h1, hs]
  · omega

/-- The long division of the normalized numerator: quotient and remainder of
`n' * 2^52 / d`, where `n' = n * 2^s`. -/
theorem bfSig_division (n d : Nat) (hn : 0 < n) (hnd : n < d) (hd : d < 2 ^ 192) :
    2 ^ 52 + (divStep d 52 ((normShift d 192 n).1 - d) 0).2 = (normShift d 192 n).1 * 2 ^ 52 / d ∧
    (divStep d 52 ((normShift d 192 n).1 - d) 0).1 = (normShift d 192 n).1 * 2 ^ 52 % d ∧
    (divStep d 52 ((normShift d 192 n).1 - d) 0).2 < 2 ^ 52 := by
  have hd0 : 0 < d := by omega
  obtain ⟨a, b, _, _, _⟩ := normShift_facts n d hn hnd hd
  generalize (normShift d 192 n).1 = n' at *
  have hr0 : n' - d < d := by omega
  have hdiv := divStep_spec d hd0 52 (n' - d) 0 hr0
  have hX : n' * 2 ^ 52 = (n' - d) * 2 ^ 52 + 2 ^ 52 * d := by
    have h3 : n' = (n' - d) + d := by omega
    calc n' * 2 ^ 52 = ((n' - d) + d) * 2 ^ 52 := by rw [← h3]
      _ = (n' - d) * 2 ^ 52 + 2 ^ 52 * d := by rw [Nat.add_mul, Nat.mul_comm d]
  have hq : n' * 2 ^ 52 / d = 2 ^ 52 + (n' - d) * 2 ^ 52 / d := by
    rw [hX, Nat.add_mul_div_right _ _ hd0, Nat.add_comm]
  have hm : n' * 2 ^ 52 % d = (n' - d) * 2 ^ 52 % d := by
    rw [hX, Nat.add_mul_mod_self_right]
  have hlt : (n' - d) * 2 ^ 52 / d < 2 ^ 52 := by
    apply Nat.div_lt_of_lt_mul
    exact Nat.mul_lt_mul_of_pos_right hr0 (Nat.two_pow_pos 52)
  rw [hdiv]
  simp only [Nat.zero_mul, Nat.zero_add]
  exact ⟨hq.symm, hm.symm, hlt⟩

theorem bfSig_eq_sigRound (n d : Nat) (hn : 0 < n) (hnd : n < d) (hd : d < 2 ^ 192) :
    (bfSig n d).1 = sigRound d ((normShift d 192 n).1 * 2 ^ 52) := by
  obtain ⟨h1, h2, _⟩ := bfSig_division n d hn hnd hd
  unfold bfSig bfRound sigRound
  rw [← h1, ← h2]

theorem bfSig_range (n d : Nat) (hn : 0 < n) (hnd : n < d) (hd : d < 2 ^ 192) :
    2 ^ 52 ≤ (bfSig n d).1 ∧ (bfSig n d).1 ≤ 2 ^ 53 := by
  obtain ⟨_, _, h4⟩ := bfSig_division n d hn hnd hd
  unfold bfSig bfRound
  split <;> omega

/-- Finite, positive, at most 1.0, with the exponent field in `[1, 1023]`. -/
theorem bfBits_bounds (n d : Nat) (hn : 0 < n) (hnd : n < d) (hd : d < 2 ^ 192) :
    1 ≤ expField (bfBits n d) ∧ expField (bfBits n d) ≤ 1023 ∧ bfBits n d < 2 ^ 63 ∧
    bfBits n d ≤ 0x3FF0000000000000 ∧
    (expField (bfBits n d) = 1023 → bfBits n d = 0x3FF0000000000000) := by
  obtain ⟨hlo, hhi⟩ := bfSig_range n d hn hnd hd
  obtain ⟨_, _, _, hs1, hs2⟩ := normShift_facts n d hn hnd hd
  have hs : (bfSig n d).2 = (normShift d 192 n).2 := rfl
  unfold bfBits expField
  simp only [hs]
  generalize (bfSig n d).1 = m at *
  generalize (normShift d 192 n).2 = s at *
  split
  · rename_i h; omega
  · rename_i h; omega

set_option exponentiation.threshold 2048 in
/-- The packed value equals the rounded significand: `M * 2^(e - 1075) = m * 2^(-52 - s)`
cross-multiplied into naturals, with the decoding of `decodeM` (normal numbers). -/
theorem bfBits_value (n d : Nat) (hn : 0 < n) (hnd : n < d) (hd : d < 2 ^ 192) :
    decodeM (bfBits n d) * 2 ^ (expField (bfBits n d) + 52 + (bfSig n d).2) =
      (bfSig n d).1 * 2 ^ 1075 := by
  obtain ⟨hlo, hhi⟩ := bfSig_range n d hn hnd hd
  obtain ⟨_, _, _, hs1, hs2⟩ := normShift_facts n d hn hnd hd
  have hs : (bfSig n d).2 = (normShift d 192 n).2 := rfl
  unfold bfBits expField decodeM
  simp only [hs]
  generalize (bfSig n d).1 = m at *
  generalize (normShift d 192 n).2 = s at *
  split
  · rename_i h
    have e1 : (1024 - s) * 2 ^ 52 / 2 ^ 52 % 2048 = 1024 - s := by omega
    have e2 : (1024 - s) * 2 ^ 52 % 2 ^ 52 = 0 := by omega
    have e3 : ¬ (1024 - s) * 2 ^ 52 / 2 ^ 52 % 2048 = 0 := by omega
    simp only [e3, ↓reduceIte]
    rw [e1, e2]
    have e4 : 1024 - s + 52 + s = 1076 := by omega
    rw [e4, h, Nat.zero_add, ← Nat.pow_add]
    all_goals rfl
  · rename_i h
    have e1 : ((1023 - s) * 2 ^ 52 + m % 2 ^ 52) / 2 ^ 52 % 2048 = 1023 - s := by omega
    have e2 : ((1023 - s) * 2 ^ 52 + m % 2 ^ 52) % 2 ^ 52 = m % 2 ^ 52 := by omega
    have e3 : ¬ ((1023 - s) * 2 ^ 52 + m % 2 ^ 52) / 2 ^ 52 % 2048 = 0 := by omega
    simp only [e3, ↓reduceIte]
    rw [e1, e2]
    have e4 : 1023 - s + 52 + s = 1075 := by omega
    have e5 : m % 2 ^ 52 + 2 ^ 52 = m := by omega
    rw [e4, e5]

/-- Clamps: `spend <= 0 -> +0.0`, `spend >= budget -> 1.0`; otherwise the fraction is at
most `1.0`. -/
theorem bfFull_clamps (n d : Nat) (_hd : 0 < d) (hd2 : d < 2 ^ 192) :
    (n = 0 → bfFull n d = 0) ∧ (0 < n → d ≤ n → bfFull n d = 0x3FF0000000000000) ∧
    bfFull n d ≤ 0x3FF0000000000000 := by
  refine ⟨fun h => by simp [bfFull, h], fun h1 h2 => ?_, ?_⟩
  · simp [bfFull, Nat.pos_iff_ne_zero.mp h1, h2]
  · by_cases h0 : n = 0
    · simp [bfFull, h0]
    · by_cases h1 : d ≤ n
      · simp [bfFull, h0, h1]
      · have := (bfBits_bounds n d (Nat.pos_of_ne_zero h0) (by omega) hd2).2.2.2.1
        simp [bfFull, h0, h1, this]

/-- Witnesses: `1/3`, both exact halfway ties `1/2 + 2^-54` (to the even `0.5`) and
`1/2 + 3 * 2^-54` (to the even `0.5 + 2^-52`), the carry into the next binade, and clamps. -/
theorem bf_witnesses :
    bfBits 1 3 = 0x3FD5555555555555 ∧
    bfBits 9007199254740993 18014398509481984 = 0x3FE0000000000000 ∧
    bfBits 9007199254740995 18014398509481984 = 0x3FE0000000000002 ∧
    bfBits 18014398509481983 18014398509481984 = 0x3FF0000000000000 ∧
    bfFull 0 5 = 0 ∧ bfFull 5 5 = 0x3FF0000000000000 ∧ bfFull 7 5 = 0x3FF0000000000000 := by
  decide +kernel

/-! ### Unpublished differences and the dashboard click

`commit` advances the generation exactly when some dirty component bit is set.
Differences confined to unpublished (hidden) inputs set no bit, so the visible
menu is not rebuilt and old tokens stay valid; an accepted `open_dashboard`
always forces the Controls bit, so the generation advances and every earlier
token dies. -/

/-- The generation after a commit with `dirty` the number of set component bits
(plus one when a dashboard focus was requested). -/
def commitGen (dirty focus : Nat) (gen : Nat) : Nat := if dirty + focus = 0 then gen else gen + 1

/-- Only-unpublished differences: no dirty bit, no focus, same generation. -/
theorem unpublished_diff_keeps_generation (gen : Nat) : commitGen 0 0 gen = gen := by
  simp [commitGen]

/-- Any visible difference or a dashboard focus request advances by exactly one. -/
theorem visible_change_advances (dirty focus gen : Nat) (h : dirty + focus ≠ 0) :
    commitGen dirty focus gen = gen + 1 := by
  unfold commitGen
  split <;> omega

/-- `activate("open_dashboard")` requests focus (Controls is dirty): `+1`, and the
pre-click token no longer matches the live generation. -/
theorem dashboard_click_kills_old_token (inst gen : Nat) (enabled : Bool) :
    commitGen 0 1 gen = gen + 1 ∧ acceptClick true inst (commitGen 0 1 gen) inst gen enabled = false := by
  simp [commitGen, acceptClick]


end TrayModel
