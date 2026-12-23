import Std

namespace SettingsGeometry

abbrev Size := Nat × Nat

def usable (s : Size) : Bool := decide (300 ≤ s.1) && decide (320 ≤ s.2)

-- The published size is what the host last recorded. The live size is the view.
structure State where
  published : Size
  live : Size
  visible : Bool
  queued : Nat

inductive Event where
  | resize (size : Size)
  | publish
  | submit
  | press
  | draft
  | drain

def revoke (s : State) : State := { s with visible := false, queued := 0 }

-- Every input path first compares the two sizes.
def observe (s : State) : State := if s.published = s.live then s else revoke s

-- A control press needs a submitted frame. A draft edit does not.
def accepts (s : State) (needsFrame : Bool) : Bool :=
  (!needsFrame || s.visible) && usable s.published && decide (s.published = s.live)

def enqueue (s : State) (ok : Bool) : State :=
  if ok then { s with queued := s.queued + 1 } else s

def advance (s : State) : Event → State
  | .resize size => { s with live := size }
  | .publish => revoke { s with published := s.live }
  | .submit => { observe s with visible := decide ((observe s).published = (observe s).live) }
  | .press => enqueue (observe s) (accepts (observe s) true)
  | .draft => enqueue (observe s) (accepts (observe s) false)
  | .drain => { observe s with queued := 0 }

def delivered (s : State) : Event → Nat
  | .drain => (observe s).queued
  | _ => 0

theorem observe_mismatch (s : State) (h : s.published ≠ s.live) : observe s = revoke s := by
  unfold observe
  split
  · rename_i same
    exact (h same).elim
  · rfl

theorem delivery_implies_match (s : State) (e : Event) (h : delivered s e ≠ 0) :
    s.published = s.live := by
  cases e with
  | drain =>
    by_cases same : s.published = s.live
    · exact same
    · have empty : delivered s .drain = 0 := by
        show (observe s).queued = 0
        rw [observe_mismatch s same]
        rfl
      exact (h empty).elim
  | resize _ => exact (h rfl).elim
  | publish => exact (h rfl).elim
  | submit => exact (h rfl).elim
  | press => exact (h rfl).elim
  | draft => exact (h rfl).elim

theorem mismatch_empties (s : State) (h : s.published ≠ s.live) :
    (advance s .drain).queued = 0 ∧ delivered s .drain = 0 := by
  refine ⟨rfl, ?_⟩
  show (observe s).queued = 0
  rw [observe_mismatch s h]
  rfl

theorem mismatch_accepts_nothing (s : State) (needsFrame : Bool) (h : s.published ≠ s.live) :
    (enqueue (observe s) (accepts (observe s) needsFrame)).queued = 0 := by
  have rejected : accepts (revoke s) needsFrame = false := by
    unfold accepts revoke
    simp [h]
  rw [observe_mismatch s h, rejected]
  rfl

def WellFormed (s : State) : Prop := s.queued ≠ 0 → usable s.published = true

theorem observe_wellFormed (s : State) (h : WellFormed s) : WellFormed (observe s) := by
  unfold observe
  split
  · exact h
  · intro queued
    exact (queued rfl).elim

theorem enqueue_wellFormed (s : State) (needsFrame : Bool) (h : WellFormed s) :
    WellFormed (enqueue s (accepts s needsFrame)) := by
  unfold enqueue
  split
  · rename_i ok
    intro _
    show usable s.published = true
    unfold accepts at ok
    simp only [Bool.and_eq_true] at ok
    exact ok.1.2
  · exact h

theorem advance_wellFormed (s : State) (e : Event) (h : WellFormed s) :
    WellFormed (advance s e) := by
  cases e with
  | resize _ => exact h
  | publish =>
    intro queued
    exact (queued rfl).elim
  | submit => exact observe_wellFormed s h
  | press => exact enqueue_wellFormed _ _ (observe_wellFormed s h)
  | draft => exact enqueue_wellFormed _ _ (observe_wellFormed s h)
  | drain =>
    intro queued
    exact (queued rfl).elim

theorem delivery_usable (s : State) (e : Event) (h : WellFormed s) (d : delivered s e ≠ 0) :
    usable s.published = true := by
  have same := delivery_implies_match s e d
  have unchanged : observe s = s := by
    unfold observe
    split
    · rfl
    · rename_i differs
      exact (differs same).elim
  cases e with
  | drain =>
    have queued : (observe s).queued ≠ 0 := d
    rw [unchanged] at queued
    exact h queued
  | resize _ => exact (d rfl).elim
  | publish => exact (d rfl).elim
  | submit => exact (d rfl).elim
  | press => exact (d rfl).elim
  | draft => exact (d rfl).elim

def Revoked (s : State) : Prop := s.visible = false ∧ s.queued = 0

theorem revoked_quiet (s : State) (e : Event) (h : Revoked s)
    (notSubmit : e ≠ .submit) (notDraft : e ≠ .draft) :
    Revoked (advance s e) ∧ delivered s e = 0 := by
  have seen : Revoked (observe s) := by
    unfold observe
    split
    · exact h
    · exact ⟨rfl, rfl⟩
  cases e with
  | resize _ => exact ⟨h, rfl⟩
  | publish => exact ⟨⟨rfl, rfl⟩, rfl⟩
  | submit => exact (notSubmit rfl).elim
  | draft => exact (notDraft rfl).elim
  | press =>
    refine ⟨?_, rfl⟩
    have rejected : accepts (observe s) true = false := by
      unfold accepts
      rw [seen.1]
      rfl
    show Revoked (enqueue (observe s) (accepts (observe s) true))
    rw [rejected]
    exact seen
  | drain => exact ⟨⟨seen.1, rfl⟩, seen.2⟩

def total (s : State) : List Event → Nat
  | [] => 0
  | e :: rest => delivered s e + total (advance s e) rest

-- Revoked input is never replayed. Only a new submission or a new edit can
-- lead to another delivery.
theorem no_replay (s : State) (events : List Event) (h : Revoked s)
    (quiet : ∀ e ∈ events, e ≠ .submit ∧ e ≠ .draft) : total s events = 0 := by
  induction events generalizing s with
  | nil => rfl
  | cons e rest ih =>
    have head := quiet e (List.Mem.head _)
    have later := revoked_quiet s e h head.1 head.2
    show delivered s e + total (advance s e) rest = 0
    rw [later.2, ih (advance s e) later.1 (fun x member => quiet x (List.Mem.tail _ member))]

end SettingsGeometry

def vectorExtents : List (Nat × Nat) :=
  [(960, 720), (1040, 760), (299, 720), (960, 319), (300, 320)]

-- Lines are: published width and height, live width and height, delivered.
def main : IO Unit := do
  let mut count := 0
  for published in vectorExtents do
    for live in vectorExtents do
      let start : SettingsGeometry.State := ⟨published, live, true, 1⟩
      let out := SettingsGeometry.delivered start .drain
      IO.println s!"V {published.1} {published.2} {live.1} {live.2} {out}"
      count := count + 1
  IO.println s!"end {count}"
