namespace GaugeUsage
def cell (row col : Nat) := 2 + 3 * row + col
theorem valid_cell (r c : Nat) (hr : r < 11) (hc : c < 3) :
    2 ≤ cell r c ∧ cell r c < 35 ∧ (cell r c - 2) / 3 = r ∧ (cell r c - 2) % 3 = c := by
  unfold cell
  omega
theorem independent (x bit : BitVec 32) : (x ^^^ bit) ^^^ bit = x := by
  simp [BitVec.xor_assoc]
end GaugeUsage
