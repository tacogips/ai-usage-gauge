namespace GaugePrefs

-- Two overrideable preference fields: refresh seconds and budget cents
-- (0 means no budget). `none` in a patch means "not touched".
structure S where
  refresh : Nat
  budget : Nat
  deriving DecidableEq

structure P where
  refresh : Option Nat
  budget : Option Nat

-- Merge only the touched fields (production: apply_patch on the saved baseline).
def merge (s : S) (p : P) : S :=
  { refresh := p.refresh.getD s.refresh, budget := p.budget.getD s.budget }

-- A launch projection: explicit command-line values overlay the saved baseline.
def live (saved : S) (o : P) : S := merge saved o

-- Commit succeeds only when the record was replaced; failure and discard keep
-- the previous committed value.
def commit (stored : Bool) (s : S) (p : P) : S :=
  if stored then merge s p else s

def discard (s : S) (_draft : P) : S := s

theorem restore_committed (s : S) (r : Nat) (p : P) (h : p.refresh = some r) :
    (commit true s p).refresh = r := by
  simp [commit, merge, h]

theorem untouched_preserved (s : S) (p : P) (h : p.refresh = none) :
    (commit true s p).refresh = s.refresh := by
  simp [commit, merge, h]

theorem untouched_budget_preserved (s : S) (p : P) (h : p.budget = none) :
    (commit true s p).budget = s.budget := by
  simp [commit, merge, h]

-- An override is visible in the live view but is never captured into the
-- saved record by a patch that did not touch the field.
theorem override_not_captured (s : S) (o p : P) (r : Nat)
    (ho : o.refresh = some r) (hp : p.refresh = none) :
    (live s o).refresh = r ∧ (commit true s p).refresh = s.refresh := by
  constructor
  · simp [live, merge, ho]
  · simp [commit, merge, hp]

theorem failure_inert (s : S) (p : P) : commit false s p = s := by
  simp [commit]

theorem discard_inert (s : S) (p : P) : discard s p = s := by
  rfl

theorem commit_idempotent (s : S) (p : P) :
    commit true (commit true s p) p = commit true s p := by
  obtain ⟨pr, pb⟩ := p
  cases pr <;> cases pb <;> simp [commit, merge]

-- Restart restores exactly what was committed.
def restart (disk : S) : S := disk

theorem restart_restores (s : S) (p : P) :
    restart (commit true s p) = commit true s p := by
  rfl

end GaugePrefs
