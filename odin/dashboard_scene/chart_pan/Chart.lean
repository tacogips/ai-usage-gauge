import Std

namespace Chart

-- Fixed-point units are 1/256 of a logical point. Domain restrictions
-- on the native inputs are checked before conversion to integers.
def move (pos limit delta : Int) := max 0 (min limit (pos - delta))
def wheel (x y : Int) (shift : Bool) := if x != 0 then x else if shift then y else 0
def drag (pos limit prior current : Int) := move pos limit (current - prior)

theorem bounded (pos limit delta : Int) (h : 0 ≤ limit) :
    0 ≤ move pos limit delta ∧ move pos limit delta ≤ limit := by
  unfold move
  omega

theorem stationary_click (p m x : Int) (lo : 0 ≤ p) (hi : p ≤ m) :
    drag p m x x = p := by unfold drag move; omega

theorem drag_right (p m x y : Int) (lo : 0 ≤ p) (h : x ≤ y) :
    drag p m x y ≤ p := by unfold drag move; omega

theorem drag_left (p m x y : Int) (hi : p ≤ m) (h : y ≤ x) :
    p ≤ drag p m x y := by unfold drag move; omega

theorem wheel_priority (x y : Int) (s : Bool) (h : x ≠ 0) :
    wheel x y s = x := by simp [wheel, h]

theorem shifted (y : Int) : wheel 0 y true = y := by simp [wheel]
theorem vertical (y : Int) : wheel 0 y false = 0 := by simp [wheel]

def edge (p m d a : Int) :=
  if p ≤ 128 ∧ d < 0 then min 0 a + d
  else if m - 128 ≤ p ∧ 0 < d then max 0 a + d else 0

theorem interior_reset (p m d a : Int) (l : 128 < p) (r : p < m - 128) :
    edge p m d a = 0 := by unfold edge; split <;> first | omega | split <;> omega

theorem reverse_at_left (p m d a : Int) (l : p ≤ 128) (neg : d < 0) (pos : 0 ≤ a) :
    edge p m d a = d := by unfold edge; split <;> first | omega | split <;> omega

theorem reverse_at_right (p m d a : Int) (r : m - 128 ≤ p) (pos : 0 < d) (neg : a ≤ 0) :
    edge p m d a = d := by unfold edge; split <;> first | omega | split <;> omega
end Chart
