import Std
namespace Compact

def tenths (value unit : Nat) := (value * 10 + unit / 2) / unit

theorem compact_tenths_error_bound (v u : Nat)
    (units : u = 1000 ∨ u = 1000000 ∨ u = 1000000000) :
    tenths v u * u ≤ v * 10 + u / 2 ∧
    v * 10 < tenths v u * u + u / 2 := by
  rcases units with rfl | rfl | rfl <;> unfold tenths <;> omega

theorem compact_promotion_value (v u : Nat)
    (units : u = 1000 ∨ u = 1000000) (below : v < u * 1000)
    (rounds : 10000 ≤ tenths v u) : tenths v (u * 1000) = 10 := by
  rcases units with rfl | rfl <;> unfold tenths at * <;> omega

theorem compact_intermediate_fits (v u : Nat)
    (hv : v < 2^64) (hu : u ≤ 1000000000) :
    v * 10 + u / 2 < 2^128 := by omega

#print axioms compact_tenths_error_bound
#print axioms compact_promotion_value
#print axioms compact_intermediate_fits
end Compact
