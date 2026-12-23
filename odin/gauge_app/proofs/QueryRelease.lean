import Std

namespace QueryRelease

-- Scalars copied from the worker pass. Mirrors query_release in query.odin.
structure Ev where
  scanned : Bool
  viewed : Bool
  hasTotals : Bool
  exact : Bool
  unpriced : Nat
  activeEvents : Nat
  activeHasCost : Bool
  selHasCost : Bool
  selTokens : Nat

def release (workerOk : Bool) (e : Ev) : Bool :=
  workerOk && e.scanned && e.viewed && e.hasTotals && e.exact && e.unpriced == 0 &&
    (e.activeEvents == 0 || e.activeHasCost) && (e.selHasCost || e.selTokens == 0)

-- Released totals imply every required condition.
theorem release_implies (w : Bool) (e : Ev) (h : release w e = true) :
    w = true ∧ e.scanned = true ∧ e.viewed = true ∧ e.hasTotals = true ∧
      e.exact = true ∧ e.unpriced = 0 := by
  unfold release at h
  simp only [Bool.and_eq_true, Bool.or_eq_true, beq_iff_eq] at h
  obtain ⟨⟨⟨⟨⟨⟨⟨hw, hs⟩, hv⟩, ht⟩, hx⟩, hu⟩, _⟩, _⟩ := h
  exact ⟨hw, hs, hv, ht, hx, hu⟩

-- Unpriced usage and inexact quality are failures; success and partial are disjoint.
theorem unpriced_blocks (w : Bool) (e : Ev) (h : e.unpriced ≠ 0) : release w e = false := by
  cases hr : release w e
  · rfl
  · exact absurd (release_implies w e hr).2.2.2.2.2 h

theorem inexact_blocks (w : Bool) (e : Ev) (h : e.exact = false) : release w e = false := by
  cases hr : release w e
  · rfl
  · have := (release_implies w e hr).2.2.2.2.1
    rw [h] at this
    exact absurd this (by decide)

theorem disjoint (w : Bool) (e : Ev) : (release w e && !release w e) = false := by
  cases release w e <;> rfl

-- Intervals overlap: the unpriced count is a maximum and never exceeds a sum.
theorem overlap_bound (a b : Nat) : max a b ≤ a + b := by omega

-- Resident dashboard token-quality gate (mirrors token_quality_acceptable in worker.odin).
-- Allows .partial when only Reason_Oversized (bit 5 = 32) / Reason_Discarding (bit 8 = 256)
-- are present, while blocking Stale(0), MissingInput(1), NotAdmitted(2),
-- IncompleteCoverage(3), Malformed(4), MissingContext(6), and Pending(7).
inductive TokenQuality where
  | exact
  | partialQ
  | unavailable
  deriving DecidableEq

def reasonOversized : Nat := 1 <<< 5
def reasonDiscarding : Nat := 1 <<< 8
def nonOversizedDefects : Nat :=
  (1 <<< 0) ||| (1 <<< 1) ||| (1 <<< 2) ||| (1 <<< 3) |||
  (1 <<< 4) ||| (1 <<< 6) ||| (1 <<< 7)

def tokenQualityAcceptable (tq : TokenQuality) (reasons : Nat) : Bool :=
  match tq with
  | .exact => true
  | .partialQ => (reasons &&& nonOversizedDefects) == 0
  | .unavailable => false

theorem exact_always_acceptable (r : Nat) : tokenQualityAcceptable .exact r = true := rfl

theorem unavailable_never_acceptable (r : Nat) : tokenQualityAcceptable .unavailable r = false := rfl

theorem oversized_only_acceptable :
    tokenQualityAcceptable .partialQ (reasonOversized ||| reasonDiscarding) = true := by decide

theorem malformed_bit_blocks (r : Nat) (h : (r &&& (1 <<< 4)) ≠ 0) :
    tokenQualityAcceptable .partialQ r = false := by
  unfold tokenQualityAcceptable
  simp only [beq_eq_false_iff_ne]
  intro hzero
  apply h
  have h1 : (r &&& nonOversizedDefects) &&& (1 <<< 4) = 0 := by rw [hzero]; rfl
  have h2 : (r &&& nonOversizedDefects) &&& (1 <<< 4) = r &&& (nonOversizedDefects &&& (1 <<< 4)) := by
    exact Nat.and_assoc r nonOversizedDefects (1 <<< 4)
  have h3 : nonOversizedDefects &&& (1 <<< 4) = 1 <<< 4 := by decide
  rw [h2, h3] at h1
  exact h1

theorem pending_bit_blocks (r : Nat) (h : (r &&& (1 <<< 7)) ≠ 0) :
    tokenQualityAcceptable .partialQ r = false := by
  unfold tokenQualityAcceptable
  simp only [beq_eq_false_iff_ne]
  intro hzero
  apply h
  have h1 : (r &&& nonOversizedDefects) &&& (1 <<< 7) = 0 := by rw [hzero]; rfl
  have h2 : (r &&& nonOversizedDefects) &&& (1 <<< 7) = r &&& (nonOversizedDefects &&& (1 <<< 7)) := by
    exact Nat.and_assoc r nonOversizedDefects (1 <<< 7)
  have h3 : nonOversizedDefects &&& (1 <<< 7) = 1 <<< 7 := by decide
  rw [h2, h3] at h1
  exact h1

end QueryRelease
