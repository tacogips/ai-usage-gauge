import Std

namespace SettingsGesture

-- Zero denotes the gap between targets or a disabled control.
inductive Event where
  | enter | leave | move | down | drag | up
  deriving DecidableEq, Repr

def step (held : Nat) (event : Event) (hit : Nat) : Nat × Nat :=
  match event with
  | .down => (hit, 0)
  | .leave => (0, 0)
  | .up => (0, if held = hit then held else 0)
  | _ => (if held = hit then held else 0, 0)

theorem activation (held hit : Nat) (event : Event) :
    (step held event hit).2 ≠ 0 ↔ event = .up ∧ held = hit ∧ hit ≠ 0 := by
  cases event <;> by_cases h : held = hit <;> simp_all [step]

theorem release_once (held hit next : Nat) :
    step (step held .up hit).1 .up next = (0, 0) := by
  by_cases h : (0 : Nat) = next <;> simp [step, h]

theorem drag_away_cancels (held other : Nat) (h : held ≠ other) :
    step (step held .drag other).1 .up held = (0, 0) := by
  simp [step, h]

theorem leave_cancels (held hit next : Nat) :
    step (step held .leave hit).1 .up next = (0, 0) := by
  by_cases h : (0 : Nat) = next <;> simp [step, h]

def events := [Event.enter, .leave, .move, .down, .drag, .up]
end SettingsGesture

open SettingsGesture

def main : IO Unit := do
  for held in [:11] do
    for (event, i) in events.zipIdx do
      for hit in [:11] do
        let (after, activated) := step held event hit
        IO.println s!"gesture {held} {i} {hit} {after} {activated}"
