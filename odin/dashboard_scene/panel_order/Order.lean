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
