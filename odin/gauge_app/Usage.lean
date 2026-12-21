import Std.Tactic.BVDecide

namespace GaugeUsage
def cell (row col : Nat) := 2 + 3 * row + col
theorem valid_cell (r c : Nat) (hr : r < 11) (hc : c < 3) :
    2 ≤ cell r c ∧ cell r c < 35 ∧ (cell r c - 2) / 3 = r ∧ (cell r c - 2) % 3 = c := by
  unfold cell
  omega
theorem independent (x bit : BitVec 32) : (x ^^^ bit) ^^^ bit = x := by
  simp [BitVec.xor_assoc]
end GaugeUsage

namespace GaugeUsage
-- The production guard retains the old selection when removing the last bit.
def guardedIcon (current candidate : Nat) : Nat :=
  if candidate = 0 then current else candidate

theorem guarded_icon_nonempty (current candidate : Nat) (h : current ≠ 0) :
    guardedIcon current candidate ≠ 0 := by
  unfold guardedIcon
  split <;> assumption
end GaugeUsage

namespace GaugeUsage

-- Icon selections and their allowed set are both represented by the production 32-bit mask.
def iconEligible (allowed mask : BitVec 32) : Prop :=
  mask &&& ~~~allowed = 0

def iconOneHot (bit : BitVec 32) : Prop :=
  bit = 1 ∨ bit = 2 ∨ bit = 4 ∨ bit = 8 ∨
  bit = 16 ∨ bit = 32 ∨ bit = 64 ∨ bit = 128 ∨
  bit = 256 ∨ bit = 512 ∨ bit = 1024 ∨ bit = 2048 ∨
  bit = 4096 ∨ bit = 8192

def iconCandidate (current bit : BitVec 32) : BitVec 32 := current ^^^ bit

def toggleIcon (current bit : BitVec 32) : BitVec 32 :=
  if iconCandidate current bit = 0 then current else iconCandidate current bit

theorem icon_rejection_exact (current bit : BitVec 32)
    (_currentEligible : iconEligible allowed current) (_nonempty : current ≠ 0)
    (_oneHot : iconOneHot bit) (_bitEligible : iconEligible allowed bit) :
    iconCandidate current bit = 0 ↔ current = bit := by
  unfold iconCandidate
  bv_decide

theorem icon_rejection_unchanged (current bit : BitVec 32)
    (rejected : iconCandidate current bit = 0) : toggleIcon current bit = current := by
  simp [toggleIcon, rejected]

theorem icon_toggle_nonempty (current bit : BitVec 32) (nonempty : current ≠ 0) :
    toggleIcon current bit ≠ 0 := by
  unfold toggleIcon
  split <;> assumption

theorem icon_candidate_eligible (allowed current bit : BitVec 32)
    (currentEligible : iconEligible allowed current) (bitEligible : iconEligible allowed bit) :
    iconEligible allowed (iconCandidate current bit) := by
  unfold iconEligible iconCandidate at *
  apply BitVec.eq_of_getLsbD_eq
  intro i
  have hc := congrArg (fun x : BitVec 32 => x.getLsbD i) currentEligible
  have hb := congrArg (fun x : BitVec 32 => x.getLsbD i) bitEligible
  simp only [BitVec.getLsbD_and, BitVec.getLsbD_xor, BitVec.getLsbD_not] at *
  clear currentEligible bitEligible
  cases h₁ : current.getLsbD i <;> cases h₂ : bit.getLsbD i <;> cases h₃ : allowed.getLsbD i <;> simp_all

theorem icon_toggle_eligible (allowed current bit : BitVec 32)
    (currentEligible : iconEligible allowed current) (bitEligible : iconEligible allowed bit) :
    iconEligible allowed (toggleIcon current bit) := by
  unfold toggleIcon
  split
  · exact currentEligible
  · exact icon_candidate_eligible allowed current bit currentEligible bitEligible
end GaugeUsage
