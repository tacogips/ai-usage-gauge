namespace GaugeMenu

-- Entry classes of the logical tray model as seen by the native projection.
inductive Kind where
  | separator
  | command
  | reading
  | hidden
  deriving DecidableEq

-- Published rows are commands and live readings. Preference rows and
-- separators of the logical model are never installed as actions.
def published : Kind → Bool
  | .command => true
  | .reading => true
  | .separator => false
  | .hidden => false

theorem hidden_never_published : published .hidden = false := rfl

theorem published_iff (k : Kind) : published k = true ↔ (k = .command ∨ k = .reading) := by
  cases k <;> simp [published]

-- The native id keeps the original entry index; compaction never changes it.
def numericId (i : Nat) : Nat := i + 1
def indexOf (id : Nat) : Nat := id - 1

theorem id_roundtrip (i : Nat) : indexOf (numericId i) = i := by
  unfold indexOf numericId
  omega

theorem id_injective (i j : Nat) (h : numericId i = numericId j) : i = j := by
  unfold numericId at h
  omega

theorem id_nonzero (i : Nat) : numericId i ≠ 0 := by
  unfold numericId
  omega

inductive Outcome where
  | ok
  | stale
  | hidden
  | disabled
  deriving DecidableEq

-- Admission order: stale installation, hidden, then enabled commands.
def admit (stale : Bool) (k : Kind) (enabled : Bool) : Outcome :=
  if stale = true then .stale
  else if published k = false then .hidden
  else if k = .command ∧ enabled = true then .ok
  else .disabled

theorem stale_is_rejected (k : Kind) (e : Bool) : admit true k e = .stale := by
  simp [admit]

theorem hidden_is_rejected (k : Kind) (e : Bool) (h : published k = false) :
    admit false k e = .hidden := by
  simp [admit, h]

theorem ok_implies_enabled_command (s : Bool) (k : Kind) (e : Bool)
    (h : admit s k e = .ok) : k = .command ∧ e = true := by
  unfold admit at h
  split at h
  · cases h
  · split at h
    · cases h
    · split at h
      · assumption
      · cases h

theorem hidden_never_ok (s e : Bool) : admit s .hidden e ≠ .ok := by
  intro h
  have := ok_implies_enabled_command s .hidden e h
  exact absurd this.1 (by decide)

theorem separator_never_ok (s e : Bool) : admit s .separator e ≠ .ok := by
  intro h
  have := ok_implies_enabled_command s .separator e h
  exact absurd this.1 (by decide)

-- A separator is emitted only in front of a published row, and only when a
-- published row precedes it. `none` is a separator, `some id` a row.
def pendingAfterSeparator (emitted : Nat) : Bool := decide (0 < emitted)

theorem no_separator_before_first_row : pendingAfterSeparator 0 = false := by
  decide

def rowOut (emitted : Nat) (pending : Bool) (i : Nat) : List (Option Nat) :=
  if pending = true ∧ 0 < emitted then [none, some (numericId i)] else [some (numericId i)]

theorem row_block_ends_with_row (e : Nat) (p : Bool) (i : Nat) :
    (rowOut e p i).getLast? = some (some (numericId i)) := by
  unfold rowOut
  split <;> simp

theorem separator_needs_earlier_row (e : Nat) (p : Bool) (i : Nat)
    (h : (rowOut e p i).head? = some none) : 0 < e := by
  unfold rowOut at h
  split at h
  · rename_i hc
    exact hc.2
  · simp at h

end GaugeMenu
