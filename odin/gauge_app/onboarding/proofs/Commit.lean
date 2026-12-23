import Std

namespace OnboardingCommit

-- Mirrors `commit_verdict` and the published record of model.odin.
inductive Verdict where
  | allowed
  | denied
  | stale
  | overflow
  deriving DecidableEq

def verdict (approved valid lease : Bool) (expected stored limit : Nat) : Verdict :=
  if approved && valid && lease then
    if expected = stored then
      if limit ≤ stored then Verdict.overflow else Verdict.allowed
    else Verdict.stale
  else Verdict.denied

structure Store where
  sel : Nat
  rev : Nat

-- Publication replaces the selection and advances the revision once, and only
-- when the verdict is `allowed`.
def commit (st : Store) (draft : Nat) (approved valid lease : Bool)
    (expected limit : Nat) : Store :=
  match verdict approved valid lease expected st.rev limit with
  | Verdict.allowed => { sel := draft, rev := st.rev + 1 }
  | _ => st

-- A failure before the rename leaves the store untouched.
def attempt (st : Store) (draft : Nat) (approved valid lease : Bool)
    (expected limit : Nat) (failsBeforeRename : Bool) : Store :=
  if failsBeforeRename then st else commit st draft approved valid lease expected limit

theorem allowed_requires {a v l : Bool} {e s lim : Nat}
    (h : verdict a v l e s lim = Verdict.allowed) :
    a = true ∧ v = true ∧ l = true ∧ e = s ∧ s < lim := by
  unfold verdict at h
  split at h
  · rename_i hg
    split at h
    · rename_i he
      split at h
      · simp at h
      · rename_i hl
        have hg' : a = true ∧ v = true ∧ l = true := by
          revert hg
          cases a <;> cases v <;> cases l <;> decide
        exact ⟨hg'.1, hg'.2.1, hg'.2.2, he, by omega⟩
    · simp at h
  · simp at h

theorem failed_preserves (st : Store) (d : Nat) (a v l : Bool) (e lim : Nat)
    (h : verdict a v l e st.rev lim ≠ Verdict.allowed) :
    commit st d a v l e lim = st := by
  unfold commit
  cases hv : verdict a v l e st.rev lim with
  | allowed => exact absurd hv h
  | denied => rfl
  | stale => rfl
  | overflow => rfl

-- Any change of revision needs approval, validation, the lease and a base
-- revision equal to the stored one.
theorem revision_change_requires (st : Store) (d : Nat) (a v l : Bool) (e lim : Nat)
    (h : (commit st d a v l e lim).rev ≠ st.rev) :
    a = true ∧ v = true ∧ l = true ∧ e = st.rev ∧ st.rev < lim := by
  revert h
  unfold commit
  cases hv : verdict a v l e st.rev lim with
  | allowed => intro _; exact allowed_requires hv
  | denied => intro h; exact absurd rfl h
  | stale => intro h; exact absurd rfl h
  | overflow => intro h; exact absurd rfl h

theorem unapproved_preserves (st : Store) (d : Nat) (v l : Bool) (e lim : Nat) :
    commit st d false v l e lim = st := by
  apply failed_preserves
  intro hv
  have := (allowed_requires hv).1
  simp at this

theorem unvalidated_preserves (st : Store) (d : Nat) (a l : Bool) (e lim : Nat) :
    commit st d a false l e lim = st := by
  apply failed_preserves
  intro hv
  have := (allowed_requires hv).2.1
  simp at this

theorem leaseless_preserves (st : Store) (d : Nat) (a v : Bool) (e lim : Nat) :
    commit st d a v false e lim = st := by
  apply failed_preserves
  intro hv
  have := (allowed_requires hv).2.2.1
  simp at this

theorem stale_rejected (st : Store) (d : Nat) (a v l : Bool) (e lim : Nat)
    (h : e ≠ st.rev) : commit st d a v l e lim = st := by
  apply failed_preserves
  intro hv
  exact h (allowed_requires hv).2.2.2.1

-- A full revision counter never wraps: the commit is refused.
theorem overflow_rejected (st : Store) (d : Nat) (a v l : Bool) (e lim : Nat)
    (h : lim ≤ st.rev) : commit st d a v l e lim = st := by
  apply failed_preserves
  intro hv
  have := (allowed_requires hv).2.2.2.2
  omega

theorem bounded (st : Store) (d : Nat) (a v l : Bool) (e lim : Nat)
    (h : st.rev ≤ lim) : (commit st d a v l e lim).rev ≤ lim := by
  unfold commit
  cases hv : verdict a v l e st.rev lim with
  | allowed =>
    have := (allowed_requires hv).2.2.2.2
    show st.rev + 1 ≤ lim
    omega
  | denied => exact h
  | stale => exact h
  | overflow => exact h

theorem prerename_failure_preserves (st : Store) (d : Nat) (a v l : Bool) (e lim : Nat) :
    attempt st d a v l e lim true = st := by
  simp [attempt]

theorem success_advances_once (st : Store) (d : Nat) (lim : Nat) (h : st.rev < lim) :
    (attempt st d true true true st.rev lim false) = { sel := d, rev := st.rev + 1 } := by
  have hv : verdict true true true st.rev st.rev lim = Verdict.allowed := by
    unfold verdict
    simp
    omega
  simp [attempt, commit, hv]

end OnboardingCommit
