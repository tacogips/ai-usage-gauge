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


/-! ### Exact 10-byte `settings-v1` codec and `enable_newly_configured` -/

structure Settings where
  showCost : Bool
  weekly   : Bool
  enabled  : Nat -- source bits 1..7
  refresh  : Nat -- 1..3600
  budget   : Nat -- 0 (absent) or 1..99_999_999
  deriving DecidableEq

def Settings.valid (s : Settings) : Prop :=
  0 < s.enabled ∧ s.enabled < 8 ∧ 1 ≤ s.refresh ∧ s.refresh ≤ 3600 ∧ s.budget ≤ 99999999

def b2n (b : Bool) : Nat := if b then 1 else 0

/-- `PREFS_LEN = 10`, `PREFS_VERSION = 1`. -/
def encode (s : Settings) : List Nat :=
  [1, b2n s.showCost, b2n s.weekly, s.enabled, s.refresh % 256, s.refresh / 256 % 256,
   s.budget % 256, s.budget / 256 % 256, s.budget / 65536 % 256, s.budget / 16777216 % 256]

def decode : List Nat → Option Settings
  | [v, sc, cy, en, r0, r1, b0, b1, b2, b3] =>
    if v = 1 ∧ sc ≤ 1 ∧ cy ≤ 1 ∧ 0 < en ∧ en < 8 ∧ r0 < 256 ∧ r1 < 256 ∧
       b0 < 256 ∧ b1 < 256 ∧ b2 < 256 ∧ b3 < 256 ∧
       1 ≤ r0 + 256 * r1 ∧ r0 + 256 * r1 ≤ 3600 ∧
       b0 + 256 * b1 + 65536 * b2 + 16777216 * b3 ≤ 99999999 then
      some { showCost := decide (sc = 1), weekly := decide (cy = 1), enabled := en,
             refresh := r0 + 256 * r1, budget := b0 + 256 * b1 + 65536 * b2 + 16777216 * b3 }
    else none
  | _ => none

theorem encode_length (s : Settings) : (encode s).length = 10 := by simp [encode]

theorem decode_encode (s : Settings) (h : s.valid) : decode (encode s) = some s := by
  rcases s with ⟨sc, cy, en, rf, bd⟩
  obtain ⟨h1, h2, h3, h4, h5⟩ := h
  dsimp only at h1 h2 h3 h4 h5
  cases sc <;> cases cy <;> simp [encode, decode, b2n] <;> omega

theorem decode_rejects_length (bs : List Nat) (h : bs.length ≠ 10) : decode bs = none := by
  match bs with
  | [] => rfl
  | [_] => rfl
  | [_, _] => rfl
  | [_, _, _] => rfl
  | [_, _, _, _] => rfl
  | [_, _, _, _, _] => rfl
  | [_, _, _, _, _, _] => rfl
  | [_, _, _, _, _, _, _] => rfl
  | [_, _, _, _, _, _, _, _] => rfl
  | [_, _, _, _, _, _, _, _, _] => rfl
  | [_, _, _, _, _, _, _, _, _, _] => exact absurd rfl h
  | _ :: _ :: _ :: _ :: _ :: _ :: _ :: _ :: _ :: _ :: _ :: _ => rfl

theorem decode_rejects_version (rest : List Nat) (v : Nat) (h : v ≠ 1) :
    decode (v :: rest) = none := by
  match rest with
  | [_, _, _, _, _, _, _, _, _] => simp [decode, h]
  | [] | [_] | [_, _] | [_, _, _] | [_, _, _, _] | [_, _, _, _, _] | [_, _, _, _, _, _]
  | [_, _, _, _, _, _, _] | [_, _, _, _, _, _, _, _] => rfl
  | _ :: _ :: _ :: _ :: _ :: _ :: _ :: _ :: _ :: _ :: _ => rfl

/-- Pure `enable_newly_configured`: `added = (new &~ old) & 7`; saved bits are kept and
    added bits switched on; previously configured-but-disabled kinds stay off. -/
def enableNew (saved old new : Nat) : Nat :=
  let added := (new ^^^ (new &&& old)) &&& 7
  if added = 0 then saved else (saved ||| added) &&& 7

/-- Over every 3-bit source mask: newly configured bits are enabled, previously enabled bits
    stay on, previously configured-but-disabled bits stay off, a non-empty mask stays
    non-empty and the result is a valid source mask. -/
theorem enableNew_conserves :
    ∀ saved : Fin 8, ∀ old : Fin 8, ∀ new : Fin 8,
      enableNew saved old new < 8 ∧
      (saved ||| ((new ^^^ (new &&& old)) &&& 7)) = enableNew saved old new ∧
      (saved &&& enableNew saved old new) = saved ∧
      (((old &&& new) ^^^ ((old &&& new) &&& saved)) &&& enableNew saved old new) = 0 ∧
      (saved ≠ 0 → enableNew saved old new ≠ 0) := by
  decide

end GaugePrefs
