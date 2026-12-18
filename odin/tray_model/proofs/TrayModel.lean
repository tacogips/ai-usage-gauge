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

/-- Ten items of at most 294 columns plus nine 14 column gaps fit 3066. -/
theorem strip_width_bound (n s : Nat) (h1 : 1 ≤ n) (h2 : n ≤ 10) (hs : s ≤ n * 294) :
    s + (n - 1) * 14 ≤ 3066 := by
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

A selection is a number below 1024 whose digit `i` in base 2 says whether the
chart with table index `i` (0..9) is selected. Membership is arithmetic, so the
specification does not use the bit operations of the Odin code. The mapping from
table index to the sparse hardware bits is checked by the differential oracle. -/

def memb (n i : Nat) : Bool := n / 2 ^ i % 2 == 1

def cnt (n : Nat) : Nat := (List.range 10).countP (fun i => memb n i)

/-- An empty selection becomes the Budget chart (index 0). -/
def normSet (n : Nat) : Nat := if cnt n = 0 then 1 else n

/-- Symmetric difference with the singleton `{i}`. -/
def flipBit (n i : Nat) : Nat := if memb n i then n - 2 ^ i else n + 2 ^ i

/-- A pie row is disabled only when it is the sole selected chart. -/
def pieEnabledN (n i : Nat) : Bool := !(memb n i && decide (cnt n ≤ 1))

def clickPie (n i : Nat) : Nat := if pieEnabledN n i then flipBit n i else n

-- Keep the executable specification arithmetic. Prove that adding or
-- subtracting a single power of two toggles exactly the corresponding bit,
-- then count the changed digit in a prefix of any length covering that bit.
private theorem member_bit (n i : Nat) : memb n i = n.testBit i := by
  apply Bool.eq_iff_iff.mpr
  simp [memb, Nat.testBit_eq_decide_div_mod_eq]

private theorem add_clear (n i : Nat) (hc : n.testBit i = false) :
    n + 2^i = n ^^^ 2^i := by
  apply Nat.eq_of_testBit_eq
  intro j
  rw [Nat.testBit_xor, Nat.testBit_two_pow, Nat.add_comm]
  by_cases he : i = j
  · subst j
    simp [Nat.testBit_two_pow_add_eq]
  simp only [he, decide_false, Bool.xor_false]
  by_cases hl : j < i
  · exact Nat.testBit_two_pow_add_gt hl n
  obtain ⟨k, hk⟩ := Nat.exists_eq_add_of_le (show i+1 ≤ j by omega)
  rw [hk, Nat.add_comm (i+1), Nat.testBit_add, Nat.testBit_add, Nat.pow_succ,
      ← Nat.div_div_eq_div_mul, ← Nat.div_div_eq_div_mul,
      Nat.add_div_left _ (Nat.pow_pos (by decide))]
  rw [Nat.testBit_eq_decide_div_mod_eq] at hc
  simp at hc
  have eq : (n / 2^i + 1) / 2 = n / 2^i / 2 := by omega
  rw [eq]

private theorem flip_xor (n i : Nat) : flipBit n i = n ^^^ 2^i := by
  unfold flipBit
  rw [member_bit]
  split
  next hs =>
    have le := Nat.ge_two_pow_of_testBit hs
    have clear : (n - 2^i).testBit i = false := by
      have hh := Nat.testBit_two_pow_add_eq (n - 2^i) i
      rw [Nat.add_sub_of_le le, hs] at hh
      simpa using hh.symm
    have he := add_clear (n - 2^i) i clear
    rw [Nat.sub_add_cancel le] at he
    exact (show n ^^^ 2^i = n - 2^i by
      conv => lhs; rw [he, Nat.xor_assoc, Nat.xor_self, Nat.xor_zero]).symm
  next hs => exact add_clear n i (by simpa using hs)

private theorem flip_member (n i j : Nat) :
    memb (flipBit n i) j = (memb n j != decide (j = i)) := by
  rw [flip_xor, member_bit, member_bit, Nat.testBit_xor, Nat.testBit_two_pow]
  have e : decide (i = j) = decide (j = i) := by simp [eq_comm]
  rw [e]

private theorem flip_count (n i : Nat) (hi : i < 10) :
    cnt (flipBit n i) + (if memb n i then 2 else 0) = cnt n + 1 := by
  suffices ∀ k, i < k →
      (List.range k).countP (memb (flipBit n i)) + (if memb n i then 2 else 0) =
        (List.range k).countP (memb n) + 1 from this 10 hi
  intro k
  induction k with
  | zero => omega
  | succ k ih =>
    intro hk
    rw [List.range_succ, List.countP_append, List.countP_append,
        List.countP_singleton, List.countP_singleton, flip_member]
    by_cases he : k = i
    · subst k
      have same : (List.range i).countP (memb (flipBit n i)) = (List.range i).countP (memb n) := by
        apply List.countP_congr
        intro j hj
        have lt := List.mem_range.mp hj
        simp [flip_member, Nat.ne_of_lt lt]
      rw [same]
      cases memb n i <;> simp <;> omega
    · specialize ih (by omega)
      simp [he]
      omega

private theorem count_bound (n : Nat) : cnt n ≤ 10 := by
  unfold cnt
  exact Nat.le_trans List.countP_le_length (by simp)

private theorem flip_bound (n i : Nat) (hn : n < 1024) (hi : i < 10) : flipBit n i < 1024 := by
  rw [flip_xor]
  exact Nat.xor_lt_two_pow (n := 10) hn (Nat.pow_lt_pow_right (by decide) hi)

theorem norm_legal :
    ∀ n, n < 1024 → 1 ≤ cnt (normSet n) ∧ cnt (normSet n) ≤ 10 ∧ normSet n < 1024 := by
  intro n hn
  unfold normSet
  split
  · decide
  · exact ⟨by omega, count_bound n, hn⟩

theorem norm_idempotent : ∀ n, n < 1024 → normSet (normSet n) = normSet n := by
  intro n hn
  have h := (norm_legal n hn).1
  exact ite_eq_right (show cnt (normSet n) ≠ 0 by omega)

theorem norm_keeps_nonempty : ∀ n, n < 1024 → 1 ≤ cnt n → normSet n = n := by
  intro n _ hn
  exact ite_eq_right (show cnt n ≠ 0 by omega)

theorem click_is_symmetric_difference :
    ∀ n, n < 1024 → ∀ i, i < 10 → pieEnabledN n i = true →
      flipBit n i < 1024 ∧ ∀ j, j < 10 → memb (flipBit n i) j = (memb n j != decide (j = i)) := by
  intro n hn i hi _
  exact ⟨flip_bound n i hn hi, fun j _ => flip_member n i j⟩

theorem click_preserves_bounds :
    ∀ n, n < 1024 → 1 ≤ cnt n → ∀ i, i < 10 →
      1 ≤ cnt (clickPie n i) ∧ cnt (clickPie n i) ≤ 10 ∧ clickPie n i < 1024 := by
  intro n hn hc i hi
  refine ⟨?_, count_bound _, ?_⟩
  · unfold clickPie
    split
    next he =>
      have delta := flip_count n i hi
      cases h : memb n i <;> simp [pieEnabledN, h] at delta he <;> omega
    next => exact hc
  · unfold clickPie
    split
    · exact flip_bound n i hn hi
    · exact hn

theorem rejected_click_keeps_state :
    ∀ n, n < 1024 → ∀ i, i < 10 → pieEnabledN n i = false → clickPie n i = n := by
  intro n _ i _ hd
  simp [clickPie, hd]

theorem rejected_iff_sole_selected :
    ∀ n, n < 1024 → ∀ i, i < 10 →
      (pieEnabledN n i = false ↔ (memb n i = true ∧ cnt n ≤ 1)) := by
  intro n _ i _
  simp [pieEnabledN]

/-- Two clicks on the same enabled chart restore the selection. -/
theorem click_twice_restores :
    ∀ n, n < 1024 → 1 ≤ cnt n → ∀ i, i < 10 → pieEnabledN n i = true →
      clickPie (clickPie n i) i = n := by
  intro n _ hc i hi he
  have delta := flip_count n i hi
  have enabled : pieEnabledN (flipBit n i) i = true := by
    cases h : memb n i <;> simp [pieEnabledN, flip_member, h] at delta ⊢
    omega
  simp only [clickPie, he, enabled, ite_true]
  simp [flip_xor, Nat.xor_assoc]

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
def colorOfBits (bits : Nat) : Nat :=
  if signBit bits then 0 else classOf (decodeM bits) (decodeE bits)

theorem negative_is_lowest (bits : Nat) (h : signBit bits = true) : colorOfBits bits = 0 := by
  simp [colorOfBits, h]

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

theorem strip_buffers_fit_fixed_arrays (w : Nat) (h : w ≤ 3066) :
    w * 36 * 4 ≤ 3066 * 36 * 4 ∧ w * 36 ≤ 3066 * 36 := by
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

end TrayModel
