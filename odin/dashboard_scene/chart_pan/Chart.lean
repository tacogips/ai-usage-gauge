import Std

namespace Chart

-- Fixed-point units are 1/256 of a logical point. Domain restrictions
-- on the native inputs are checked before conversion to integers.
-- A negative limit is clamped to zero before use, as in pan.odin.
def lim (limit : Int) : Int := max 0 limit
def move (pos limit delta : Int) := max 0 (min (lim limit) (pos - delta))
def wheel (x y : Int) (shift : Bool) := if x != 0 then x else if shift then y else 0
def drag (pos limit prior current : Int) := move pos limit (current - prior)

theorem bounded (pos limit delta : Int) (h : 0 ≤ limit) :
    0 ≤ move pos limit delta ∧ move pos limit delta ≤ limit := by
  unfold move lim
  omega

-- Any limit, including a negative one, keeps the position in [0, max 0 limit].
theorem bounded_any (pos limit delta : Int) :
    0 ≤ move pos limit delta ∧ move pos limit delta ≤ lim limit := by
  unfold move lim
  omega

theorem negative_limit_pins_zero (pos limit delta : Int) (h : limit < 0) :
    move pos limit delta = 0 := by
  unfold move lim
  omega

theorem stationary_click (p m x : Int) (lo : 0 ≤ p) (hi : p ≤ m) :
    drag p m x x = p := by unfold drag move lim; omega

theorem drag_right (p m x y : Int) (lo : 0 ≤ p) (h : x ≤ y) :
    drag p m x y ≤ p := by unfold drag move lim; omega

theorem drag_left (p m x y : Int) (hi : p ≤ m) (h : y ≤ x) :
    p ≤ drag p m x y := by unfold drag move lim; omega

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
-- A wheel event belongs to the plot only if its viewport moved.
def pageDelta (before after dy : Int) := if before = after then dy else 0

theorem wheel_exclusive (p m dx dy : Int) (h : move p m dx ≠ p) :
    pageDelta p (move p m dx) dy = 0 := by simp [pageDelta, Ne.symm h]

theorem held_passthrough (p dy : Int) : pageDelta p p dy = dy := by simp [pageDelta]

theorem left_boundary (m dx dy : Int) (h : 0 ≤ dx) :
    pageDelta 0 (move 0 m dx) dy = dy := by
  have h0 : move 0 m dx = 0 := by unfold move lim; omega
  simp [h0, pageDelta]

theorem right_boundary (m dx dy : Int) (hm : 0 ≤ m) (h : dx ≤ 0) :
    pageDelta m (move m m dx) dy = dy := by
  have h0 : move m m dx = m := by unfold move lim; omega
  simp [h0, pageDelta]

-- None represents released capture. A capture stores the last pointer
-- coordinate and accumulated overscroll, both cleared on release.
structure Pan where
  pos : Int
  capture : Option (Int × Int)
  period : Int

def press (s : Pan) (x : Int) : Pan := ⟨s.pos, some (x, 0), 0⟩
def release (s : Pan) : Pan := ⟨s.pos, none, 0⟩

def pointerDrag (s : Pan) (m x : Int) : Pan :=
  match s.capture with
  | none => release s
  | some (prior, a) =>
    let m := lim m
    let raw := edge s.pos m (prior - x) a
    let dir : Int := if raw ≤ -20480 then -1 else if 20480 ≤ raw then 1 else 0
    ⟨drag s.pos m prior x, some (x, if dir = 0 then raw else 0), dir⟩

def scroll (s : Pan) (m dx dy : Int) (shift : Bool) : Pan × Int :=
  let p := if s.capture.isSome then s.pos else move s.pos m (wheel dx dy shift)
  (⟨p, s.capture, 0⟩, pageDelta s.pos p dy)

theorem click_release (s : Pan) (x : Int) :
    release (press s x) = ⟨s.pos, none, 0⟩ := rfl

theorem click_with_stationary_drag (s : Pan) (m x : Int)
    (lo : 0 ≤ s.pos) (hi : s.pos ≤ m) :
    pointerDrag (press s x) m x = press s x := by
  have hl : lim m = m := by unfold lim; omega
  simp [pointerDrag, press, hl, stationary_click s.pos m x lo hi, edge]

theorem released_drag_ignored (s : Pan) (m x : Int) :
    pointerDrag (release s) m x = release s := rfl

theorem wheel_during_capture (s : Pan) (m dx dy prior a : Int) (sh : Bool)
    (h : s.capture = some (prior, a)) :
    scroll s m dx dy sh = (⟨s.pos, some (prior, a), 0⟩, dy) := by
  simp [scroll, h, pageDelta]

theorem wheel_after_release (s : Pan) (m dx dy : Int) (sh : Bool) :
    let p := move s.pos m (wheel dx dy sh)
    scroll (release s) m dx dy sh = (⟨p, none, 0⟩, pageDelta s.pos p dy) := rfl

-- A stationary click anywhere inside the history must not consume the
-- next wheel event, even when the viewport is already at either edge.
theorem stationary_click_then_scroll (s : Pan) (m x dx dy : Int) (sh : Bool)
    (lo : 0 ≤ s.pos) (hi : s.pos ≤ m) :
    scroll (release (pointerDrag (press s x) m x)) m dx dy sh =
      scroll (release s) m dx dy sh := by
  rw [click_with_stationary_drag s m x lo hi]
  rfl

-- This is the directional predicate used by Quint, independent of the
-- before/after comparison used in Odin. It includes a zero-width range.
theorem click_wheel_route (s : Pan) (m x dx dy : Int) (sh : Bool)
    (lo : 0 ≤ s.pos) (hi : s.pos ≤ m) :
    let d := wheel dx dy sh
    (scroll (release (press s x)) m dx dy sh).2 =
      if (0 < d ∧ 0 < s.pos) ∨ (d < 0 ∧ s.pos < m) then 0 else dy := by
  change pageDelta s.pos (move s.pos m (wheel dx dy sh)) dy = _
  generalize wheel dx dy sh = d
  unfold pageDelta move lim
  split <;> split <;> omega

-- Pointer drags at the history edges. The reverse-scroll accumulator
-- reaches +-20480 (80 pt in 1/256 units) exactly when a period change fires.
theorem drag_period_left (s : Pan) (m x prior a : Int) (h : s.capture = some (prior, a))
    (hr : edge s.pos (lim m) (prior - x) a ≤ -20480) :
    (pointerDrag s m x).period = -1 ∧ (pointerDrag s m x).capture = some (x, 0) := by
  simp [pointerDrag, h, hr]

theorem drag_period_right (s : Pan) (m x prior a : Int) (h : s.capture = some (prior, a))
    (hr : 20480 ≤ edge s.pos (lim m) (prior - x) a) :
    (pointerDrag s m x).period = 1 ∧ (pointerDrag s m x).capture = some (x, 0) := by
  have hn : ¬ edge s.pos (lim m) (prior - x) a ≤ -20480 := by omega
  simp [pointerDrag, h, hr, hn]

theorem drag_no_period (s : Pan) (m x prior a : Int) (h : s.capture = some (prior, a))
    (hl : -20480 < edge s.pos (lim m) (prior - x) a) (hr : edge s.pos (lim m) (prior - x) a < 20480) :
    (pointerDrag s m x).period = 0 ∧
    (pointerDrag s m x).capture = some (x, edge s.pos (lim m) (prior - x) a) := by
  have h1 : ¬ edge s.pos (lim m) (prior - x) a ≤ -20480 := by omega
  have h2 : ¬ 20480 ≤ edge s.pos (lim m) (prior - x) a := by omega
  simp [pointerDrag, h, h1, h2]

-- A drag never produces a period trigger without a capture.
theorem drag_without_capture_no_period (s : Pan) (m x : Int) (h : s.capture = none) :
    (pointerDrag s m x).period = 0 := by
  simp [pointerDrag, h, release]

-- A trigger needs the pointer to start inside the 128 unit edge band.
theorem period_needs_edge (s : Pan) (m x prior a : Int) (h : s.capture = some (prior, a))
    (lo : 128 < s.pos) (hi : s.pos < lim m - 128) :
    (pointerDrag s m x).period = 0 := by
  have e0 : edge s.pos (lim m) (prior - x) a = 0 := interior_reset _ _ _ _ lo hi
  have := drag_no_period s m x prior a h (by omega) (by omega)
  exact this.1

-- Vector check mirrored by chart_pan/replay/main.odin: limit -5 and limit 0
-- both pin every move to zero.
theorem negative_vectors :
    move 100 (-5) (-50) = 0 ∧ move 0 (-5) 3 = 0 ∧ move 100 0 7 = 0 := by decide

end Chart
