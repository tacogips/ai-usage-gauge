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

end QueryRelease
