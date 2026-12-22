/-
Independent specification and proofs for dashboard_paint's scalar decisions:
ordered admission, capacity arithmetic and scratch scrubbing, viewport and clip
scaling, the sequence/owner stream and reverse unwind.

Everything is stated over unbounded Nat. Nothing transliterates an Odin
procedure: package tests (oracle_test.odin) compare the production decisions
with rows printed by the definitions below (see Main.lean.in), and the theorems
are what make those definitions trustworthy. Pointer lifetime discipline,
floating conversions, real frees, CoreText and GPU completion are NOT covered
here; they need the native evidence in check.py.

Run: .raven/raven lean prove odin/dashboard_paint/proofs/Verified.lean
No sorry, no admit, no added axioms.
-/

namespace DashboardPaint

/-! ### Ordered admission

A guard list is `(fails, error)` pairs in table order. `ff gs i` returns the
1-based index (starting from `i`) and error of the first failing guard, and
`(0, 0)` when every guard passes. -/

def ff : List (Bool × Nat) → Nat → Nat × Nat
  | [], _ => (0, 0)
  | (b, e) :: rest, i => if b then (i, e) else ff rest (i + 1)

/-- Success iff every guard passes. -/
theorem ff_pass (gs : List (Bool × Nat)) (i : Nat) (h : ∀ g ∈ gs, g.1 = false) :
    ff gs i = (0, 0) := by
  induction gs generalizing i with
  | nil => rfl
  | cons g rest ih =>
    obtain ⟨b, e⟩ := g
    have hb : b = false := h (b, e) (by simp)
    subst hb
    simp only [ff, Bool.false_eq_true, ite_false]
    exact ih (i + 1) (fun g hg => h g (by simp [hg]))

/-- Index `i + pre.length` is selected iff it fails and every earlier guard
passes, whatever follows: the tail cannot affect the result. -/
theorem ff_fail (pre : List (Bool × Nat)) (hpre : ∀ g ∈ pre, g.1 = false)
    (e : Nat) (tail : List (Bool × Nat)) (i : Nat) :
    ff (pre ++ (true, e) :: tail) i = (i + pre.length, e) := by
  induction pre generalizing i with
  | nil => simp [ff]
  | cons g rest ih =>
    obtain ⟨b, e'⟩ := g
    have hb : b = false := hpre (b, e') (by simp)
    subst hb
    have := ih (fun g hg => hpre g (by simp [hg])) (i + 1)
    simp only [List.cons_append, ff, Bool.false_eq_true, ite_false, List.length_cons]
    rw [this]
    congr 1
    omega

/-- Changing any later predicate or error cannot change a selection. -/
theorem ff_tail_independent (pre : List (Bool × Nat)) (hpre : ∀ g ∈ pre, g.1 = false)
    (e : Nat) (t1 t2 : List (Bool × Nat)) (i : Nat) :
    ff (pre ++ (true, e) :: t1) i = ff (pre ++ (true, e) :: t2) i := by
  rw [ff_fail pre hpre e t1 i, ff_fail pre hpre e t2 i]

/-- A selected index is always inside the list. -/
theorem ff_bounds (gs : List (Bool × Nat)) (i : Nat) (h : (ff gs i).1 ≠ 0) :
    i ≤ (ff gs i).1 ∧ (ff gs i).1 < i + gs.length := by
  induction gs generalizing i with
  | nil => simp [ff] at h
  | cons g rest ih =>
    obtain ⟨b, e⟩ := g
    cases b with
    | true =>
      simp only [ff, ite_true, List.length_cons]
      omega
    | false =>
      simp only [ff, Bool.false_eq_true, ite_false, List.length_cons] at h ⊢
      have := ih (i + 1) h
      omega

/-! ### Capacity arithmetic and scratch -/

/-- A descriptor count fits the signed maximum iff `count * stride ≤ M`. -/
theorem count_fits_iff (n stride M : Nat) (hs : 0 < stride) :
    n ≤ M / stride ↔ n * stride ≤ M :=
  Nat.le_div_iff_mul_le hs

/-- Inclusive budgets: every index below the used count is in bounds. -/
theorem index_in_bounds (n cap k : Nat) (hn : n ≤ cap) (hk : k < n) : k < cap := by
  omega

/-- Scratch modeled as a function. Clearing the used prefix of a scratch whose
tail is already zero restores an all-zero scratch. -/
def scrub (n : Nat) (f : Nat → Nat) : Nat → Nat :=
  fun k => if k < n then 0 else f k

theorem scrub_zero (n : Nat) (f : Nat → Nat) (htail : ∀ k, n ≤ k → f k = 0) :
    ∀ k, scrub n f k = 0 := by
  intro k
  unfold scrub
  by_cases h : k < n
  · simp [h]
  · simp [h]
    exact htail k (by omega)

/-! ### Viewport and clip scaling -/

def ViewOk (w h s : Nat) : Prop :=
  (s = 1 ∨ s = 2) ∧ 1 ≤ w ∧ 1 ≤ h ∧ w ≤ 16384 ∧ h ≤ 16384 ∧ w * s ≤ 16384 ∧ h * s ≤ 16384

instance (w h s : Nat) : Decidable (ViewOk w h s) := by
  unfold ViewOk
  infer_instance

/-- An admitted viewport yields physical extents inside 1..16384. -/
theorem view_products (w h s : Nat) (v : ViewOk w h s) :
    1 ≤ w * s ∧ w * s ≤ 16384 ∧ 1 ≤ h * s ∧ h * s ≤ 16384 := by
  obtain ⟨hs, hw, hh, _, _, hws, hhs⟩ := v
  rcases hs with rfl | rfl <;> omega

/-- Admitted logical extents and scale give exact, positive, bounded physical
pixels; the domain is stated standalone so it does not depend on `ViewOk`. -/
theorem metrics_exact (w h s pw ph : Nat)
    (hw1 : 1 ≤ w) (hh1 : 1 ≤ h) (hw2 : w ≤ 16384) (hh2 : h ≤ 16384)
    (hs : s = 1 ∨ s = 2) (hws : w * s ≤ 16384) (hhs : h * s ≤ 16384)
    (hpw : pw = w * s) (hph : ph = h * s) :
    1 ≤ pw ∧ pw ≤ 16384 ∧ 1 ≤ ph ∧ ph ≤ 16384 := by
  subst hpw hph
  rcases hs with rfl | rfl <;> omega

/-- Out-of-domain scale 0 is rejected: it would yield zero pixels. -/
theorem metrics_zero_scale (w h : Nat) : w * 0 = 0 ∧ h * 0 = 0 := by
  simp

/-- Half-open membership of a pixel center survives scaling by 1 or 2 for
integral clip endpoints (centers doubled to stay in Nat). -/
theorem clip_membership (x0 x1 px s : Nat) (hs : s = 1 ∨ s = 2) :
    (x0 * (2 * s) ≤ 2 * px + 1 ∧ 2 * px + 1 < x1 * (2 * s)) ↔
    (x0 * s ≤ px ∧ px < x1 * s) := by
  rcases hs with rfl | rfl <;> omega

/-! ### Sequence and owner stream -/

structure St where
  seq : Nat
  owner : Option Nat

/-- One submission over a bounded sequence `M` (max u64). Failure is identity. -/
def step (M : Nat) (st : St) (p : Nat × Bool) : St :=
  if st.seq < M ∧ (st.owner = none ∨ st.owner = some p.1) ∧ p.2 = true then
    { seq := st.seq + 1, owner := some p.1 }
  else st

theorem step_success (M : Nat) (st : St) (p : Nat × Bool)
    (h : st.seq < M ∧ (st.owner = none ∨ st.owner = some p.1) ∧ p.2 = true) :
    (step M st p).seq = st.seq + 1 ∧ (step M st p).owner = some p.1 := by
  unfold step
  rw [ite_eq_left h]
  exact ⟨rfl, rfl⟩

theorem step_failed_paint (M : Nat) (st : St) (c : Nat) :
    step M st (c, false) = st := by
  unfold step
  rw [ite_eq_right]
  intro h
  exact absurd h.2.2 (by simp)

theorem step_foreign (M : Nat) (st : St) (o c : Nat) (hne : o ≠ c) (ho : st.owner = some o) (ok : Bool) :
    step M st (c, ok) = st := by
  unfold step
  rw [ite_eq_right]
  intro h
  rcases h.2.1 with h1 | h1
  · rw [ho] at h1; simp at h1
  · rw [ho] at h1; simp at h1; exact hne h1

theorem step_exhausted (M : Nat) (st : St) (p : Nat × Bool) (h : ¬ st.seq < M) :
    step M st p = st := by
  unfold step
  rw [ite_eq_right]
  intro h'
  exact h h'.1

/-- No wrap, and monotonic. -/
theorem step_le (M : Nat) (st : St) (p : Nat × Bool) (hle : st.seq ≤ M) :
    st.seq ≤ (step M st p).seq ∧ (step M st p).seq ≤ M := by
  unfold step
  by_cases h : st.seq < M ∧ (st.owner = none ∨ st.owner = some p.1) ∧ p.2 = true
  · rw [ite_eq_left h]
    have := h.1
    simp only
    omega
  · rw [ite_eq_right h]
    exact ⟨Nat.le_refl _, hle⟩

/-- An established owner is never replaced. -/
theorem step_owner_stable (M : Nat) (st : St) (p : Nat × Bool) (o : Nat) (ho : st.owner = some o) :
    (step M st p).owner = some o := by
  unfold step
  by_cases h : st.seq < M ∧ (st.owner = none ∨ st.owner = some p.1) ∧ p.2 = true
  · rw [ite_eq_left h]
    rcases h.2.1 with h1 | h1
    · rw [ho] at h1; simp at h1
    · rw [ho] at h1
      simp at h1
      simp [h1]
  · rw [ite_eq_right h]
    exact ho

/-- By induction over any sequence of submissions, successful or rejected. -/
theorem run_bounded (M : Nat) (steps : List (Nat × Bool)) (st : St) (hle : st.seq ≤ M) :
    st.seq ≤ (steps.foldl (step M) st).seq ∧ (steps.foldl (step M) st).seq ≤ M := by
  induction steps generalizing st with
  | nil => exact ⟨Nat.le_refl _, hle⟩
  | cons p ps ih =>
    simp only [List.foldl_cons]
    have h1 := step_le M st p hle
    have h2 := ih (step M st p) h1.2
    exact ⟨Nat.le_trans h1.1 h2.1, h2.2⟩

/-! ### Reverse unwind -/

def unwind : List Bool → List Bool
  | [] => []
  | _ :: r => false :: unwind r

def releases : List Bool → Nat
  | [] => 0
  | b :: r => (if b then 1 else 0) + releases r

/-- Releasing every acquired resource once leaves nothing to release again. -/
theorem releases_unwind : ∀ fl : List Bool, releases (unwind fl) = 0
  | [] => rfl
  | _ :: r => by simp [unwind, releases, releases_unwind r]

theorem unwind_idem : ∀ fl : List Bool, unwind (unwind fl) = unwind fl
  | [] => rfl
  | _ :: r => by simp [unwind, unwind_idem r]

/-- Never more releases than acquisitions. -/
theorem releases_le : ∀ fl : List Bool, releases fl ≤ fl.length
  | [] => by simp [releases]
  | b :: r => by
    have := releases_le r
    cases b <;> simp [releases] <;> omega

end DashboardPaint
