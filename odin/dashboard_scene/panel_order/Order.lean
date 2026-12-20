import Std

namespace DashboardPanels

inductive Panel where
  | overview | subscription | charts | detail
  deriving DecidableEq

inductive Gesture where
  | idle | held (source : Panel) | moving (source : Panel)

def release (g : Gesture) (dst : Option Panel) : Option (Panel × Panel) :=
  match g, dst with
  | .moving p, some q => if p = q then none else some (p, q)
  | _, _ => none

theorem no_drag_no_move (p : Panel) (d : Option Panel) :
    release (.held p) d = none := by cases d <;> rfl

theorem cancelled_no_move (d : Option Panel) : release .idle d = none := by
  cases d <;> rfl

theorem outside_no_move (g : Gesture) : release g none = none := by
  cases g <;> rfl

theorem same_no_move (p : Panel) : release (.moving p) (some p) = none := by
  simp [release]

theorem accepted (p q : Panel) (h : p ≠ q) :
    release (.moving p) (some q) = some (p, q) := by simp [release, h]

inductive Moves : List Panel → List Panel → Prop where
  | stay (xs) : Moves xs xs
  | step (xs pre post : List Panel) (p q : Panel) :
    Moves xs (pre ++ p :: q :: post) → Moves xs (pre ++ q :: p :: post)

theorem preserves {xs ys : List Panel} (h : Moves xs ys) : xs.Perm ys := by
  induction h with
  | stay => exact List.Perm.refl xs
  | step pre post p q _ ih =>
    exact ih.trans (List.Perm.append_left pre (List.Perm.swap q p post))

theorem unique {xs ys : List Panel} (h : Moves xs ys) (n : xs.Nodup) : ys.Nodup :=
  (preserves h).nodup_iff.mp n

end DashboardPanels

namespace DashboardQuota
-- -1 denotes missing. Exhaustion (zero) must win over any larger quota.
def primary (w h : Int) : Int :=
  if w < 0 then h else if h < 0 then w else min w h

theorem bounds (w h : Int) (hw : -1 ≤ w ∧ w ≤ 100) (hh : -1 ≤ h ∧ h ≤ 100) :
    -1 ≤ primary w h ∧ primary w h ≤ 100 ∧
    (primary w h = -1 ↔ w = -1 ∧ h = -1) := by
  unfold primary
  split <;> first | omega | (split <;> omega)

theorem tightest (w h : Int) (hw : 0 ≤ w) (hh : 0 ≤ h) :
    primary w h = min w h := by
  unfold primary
  split <;> first | omega | (split <;> omega)
end DashboardQuota

namespace DashboardPanels
def code : Panel → Nat
  | .overview => 49
  | .subscription => 50
  | .charts => 51
  | .detail => 52

def parseCode : Nat → Option Panel
  | 49 => some .overview
  | 50 => some .subscription
  | 51 => some .charts
  | 52 => some .detail
  | _ => none

theorem code_roundtrip (p : Panel) : parseCode (code p) = some p := by
  cases p <;> rfl

theorem order_roundtrip (xs : List Panel) :
    (xs.map code).map parseCode = xs.map some := by
  induction xs with
  | nil => rfl
  | cons x xs ih => simp [List.map_cons, code_roundtrip, ih]
end DashboardPanels

namespace DashboardPanels
-- Moving one tile to a row boundary or alongside an unpaired tile
-- is insertion in a split of the remaining sequence.
theorem insert_perm (p : Panel) (a b : List Panel) :
    (a ++ p :: b).Perm (p :: (a ++ b)) := by
  induction a with
  | nil => exact .refl _
  | cons x xs ih => exact (ih.cons x).trans (List.Perm.swap p x (xs ++ b))

theorem drop_preserves (p : Panel) (a b c d : List Panel)
    (same : a ++ b = c ++ d) :
    (a ++ p :: b).Perm (c ++ p :: d) := by
  apply (insert_perm p a b).trans
  rw [same]
  exact (insert_perm p c d).symm

theorem two_columns (width : Nat) (fits : 588 ≤ width) :
    255 ≤ (width - 12) / 2 - 32 ∧
    255 ≤ width - 12 - (width - 12) / 2 - 32 := by omega

def tileCode (p : Panel) (left : Bool) := code p + if left then 16 else 0
theorem tile_roundtrip (p : Panel) (left : Bool) :
    let n := tileCode p left
    (parseCode (if n ≥ 65 then n - 16 else n), decide (n ≥ 65)) = (some p, left) := by
  cases p <;> cases left <;> rfl
end DashboardPanels

namespace DashboardPanels
-- Widths in logical points. A paired row reserves a 12pt gutter.
def panelWidth (w : Nat) :=
  let row := if w < 740 then w - 32 else w - 282
  if 588 ≤ row then (row - 12) / 2 else row

def tileWidth (panel : Nat) :=
  let inside := panel - 32
  if inside < 512 then inside else (inside - 12) / 2

theorem ring_space (w panel : Nat) (valid : 320 ≤ w)
    (placed : panelWidth w ≤ panel) : 250 ≤ tileWidth panel := by
  unfold panelWidth at placed
  unfold tileWidth
  simp only at placed ⊢
  split at placed <;> split at placed <;> split <;> omega
end DashboardPanels

namespace DashboardPanels
-- The screen-space pointer stays put while the document moves underneath.
-- The release must use the new document coordinate, even without another drag.
def afterZone (y scroll top height : Nat) : Prop :=
  top ≤ y + scroll ∧ y + scroll < top + height ∧
    78 * height < 100 * (y + scroll - top)

theorem scroll_into_after (y scroll top height : Nat)
    (inside : top ≤ y + scroll) (below : y + scroll < top + height)
    (bottom : 100 * top + 78 * height < 100 * (y + scroll)) :
    afterZone y scroll top height := by
  unfold afterZone
  omega

theorem scroll_fixture :
    ¬ afterZone 370 0 328 382 ∧ afterZone 370 300 328 382 := by
  unfold afterZone
  omega
end DashboardPanels

namespace DashboardPanels
-- Resident fixture at 960 x 720. The header is 42 points high.
theorem header_to_before (x down up : Nat)
    (hx : 266 ≤ x ∧ x < 944) (hd : 330 ≤ down ∧ down < 372)
    (hu : 74 ≤ up ∧ up < 127) :
    x - 266 < 678 ∧ down - 330 < 42 ∧
    100 * (up - 74) < 22 * 240 ∧
    release (.moving .subscription) (some .overview) = some (.subscription, .overview) := by
  exact ⟨by omega, by omega, by omega, accepted _ _ (by decide)⟩

-- Budget plus the five provider annuli, including the third provider row.
def centers (moved : Bool) : List (Nat × Nat) :=
  let y := if moved then 176 else 432
  [(647,if moved then 566 else 168),(318,y),(647,y),(318,y+112),(647,y+112),(318,y+224)]

theorem all_rings_fit (moved : Bool) :
    (centers moved).length = 6 ∧ (centers moved).Nodup ∧
    (centers moved).all (fun c => decide (24 ≤ c.1 ∧ c.1 + 24 ≤ 960 ∧
      24 ≤ c.2 ∧ c.2 + 24 ≤ 720)) = true := by
  cases moved <;> decide
end DashboardPanels

namespace DashboardPanels
-- The summary ends at 60 and the first row starts at 74. Only an
-- existing drag can use the intervening space as a drop target.
def insertion (top gap y : Nat) (down : Bool) : Option Panel :=
  if !down && decide (y + gap ≥ top ∧ y < top) then some .overview else none

theorem top_gap (y : Nat) (h : 60 ≤ y ∧ y < 74) :
    release (.moving .subscription) (insertion 74 14 y false) =
      some (.subscription, .overview) := by
  have hy : y + 14 ≥ 74 := by omega
  simp [insertion, hy, h.2, release]

theorem header_protected (y : Nat) (h : y < 60) :
    insertion 74 14 y false = none := by
  have hy : ¬ (y + 14 ≥ 74) := by omega
  simp [insertion, hy]

theorem gap_no_grab (top gap y : Nat) : insertion top gap y true = none := by
  simp [insertion]
end DashboardPanels

namespace DashboardPanels
-- An activating click on a header may precede the focus notification.
-- Gaining focus cannot discard it. Resigning focus cancels even mid-drag.
def onFocus (g : Gesture) (active : Bool) : Gesture :=
  if active then g else .idle

def beginDrag (g : Gesture) : Gesture :=
  match g with
  | .held p => .moving p
  | other => other

theorem activation_order (g : Gesture) (active : Bool) :
    beginDrag (onFocus g active) = onFocus (beginDrag g) active := by
  cases active <;> rfl

theorem first_drag (p q : Panel) (h : p ≠ q) :
    release (beginDrag (onFocus (.held p) true)) (some q) = some (p,q) :=
  accepted p q h

theorem blur_cancels (g : Gesture) (d : Option Panel) :
    release (onFocus g false) d = none := cancelled_no_move d
end DashboardPanels

namespace DashboardPanels
-- In a vertical stack a header takes the source's old side of the target
-- out of consideration. A downward drag must cross the target row.
def afterHeader (source target y : Nat) : Bool :=
  decide (source < target ∧ target ≤ y ∧ y < target + 42)

theorem header_swap (a b : Panel) (distinct : a ≠ b) (top next y : Nat)
    (below : top < next) (hit : next ≤ y ∧ y < next + 42) :
    (if afterHeader top next y then [b,a] else [a,b]) = [b,a] ∧
    release (.moving a) (some b) = some (a,b) := by
  simp [afterHeader, below, hit.1, hit.2, release, distinct]

theorem upper_header_before (source target y : Nat) (above : target < source) :
    afterHeader source target y = false := by
  simp [afterHeader, Nat.not_lt.mpr (Nat.le_of_lt above)]
end DashboardPanels

namespace DashboardPanels

def exitView (g : Gesture) (_preview : Option Panel) : Gesture × Option Panel :=
  (g, none)

theorem exit_clears_only_preview (g : Gesture) (preview : Option Panel) :
    (exitView g preview).2 = none ∧ release (exitView g preview).1 none = none := by
  cases g <;> simp [exitView, release]

theorem reentry_uses_release_target (p q : Panel) (h : p ≠ q) (preview : Option Panel) :
    release (exitView (.moving p) preview).1 (some q) = some (p,q) :=
  accepted p q h
end DashboardPanels
