/-!
Independent contracts for the tray_host mapping and routing decisions.

Stated over naturals; they do not import or restate Odin and are not a
refinement proof. `Eval.lean` evaluates these definitions on a corpus that the
compiled Odin oracle must match.-/

namespace TrayHost

/-! ### Row numbering -/

def numericId (i : Nat) : Nat := i + 1

def lookup (id n : Nat) : Option Nat :=
  if id = 0 ∨ n < id then none else some (id - 1)

theorem lookup_numeric (i n : Nat) (h : i < n) : lookup (numericId i) n = some i := by
  unfold lookup numericId
  have h1 : ¬ (i + 1 = 0 ∨ n < i + 1) := by omega
  rw [ite_eq_right h1]
  rfl

theorem lookup_numeric_out (i n : Nat) (h : n ≤ i) : lookup (numericId i) n = none := by
  unfold lookup numericId
  have h1 : (i + 1 = 0 ∨ n < i + 1) := by omega
  rw [ite_eq_left h1]

theorem lookup_zero (n : Nat) : lookup 0 n = none := by
  unfold lookup
  have h1 : (0 = 0 ∨ n < 0) := Or.inl rfl
  rw [ite_eq_left h1]

theorem lookup_some_iff (id n i : Nat) :
    lookup id n = some i ↔ (0 < id ∧ id ≤ n ∧ i = id - 1) := by
  unfold lookup
  by_cases h : id = 0 ∨ n < id
  · rw [ite_eq_left h]
    constructor
    · intro e; cases e
    · intro ⟨a, b, _⟩; exfalso; omega
  · rw [ite_eq_right h]
    constructor
    · intro e
      have e' : id - 1 = i := Option.some.inj e
      omega
    · intro ⟨_, _, c⟩
      rw [c]

theorem numeric_injective (i j : Nat) (h : numericId i = numericId j) : i = j := by
  unfold numericId at h
  omega

/-- Capacity: the largest current projection, the accepted bound and the
    native ceiling. -/
theorem row_capacity : 5 + 10 + 18 + 7 + 20 + 2 = 62 ∧ 62 ≤ 64 ∧ 64 ≤ 128 := by
  decide

/-! ### Paired media geometry -/

def stripOk (w1 h1 w2 h2 : Nat) : Prop :=
  1 ≤ w1 ∧ w1 ≤ 1841 ∧ h1 = 18 ∧ w2 = 2 * w1 ∧ h2 = 2 * h1

def gaugeOk (w1 h1 w2 h2 : Nat) : Prop :=
  w1 = 110 ∧ h1 = 18 ∧ w2 = 2 * w1 ∧ h2 = 2 * h1

def stride (w : Nat) : Nat := 4 * w
def packedLen (w h : Nat) : Nat := stride w * h

/-- Gekko's physical ceilings 4096 × 512 follow without widening acceptance. -/
theorem strip_fits_gekko (w1 h1 w2 h2 : Nat) (h : stripOk w1 h1 w2 h2) :
    w2 ≤ 4096 ∧ h2 ≤ 512 ∧ w2 ≤ 3682 ∧ h2 = 36 := by
  unfold stripOk at h
  omega

theorem gauge_fits_gekko (w1 h1 w2 h2 : Nat) (h : gaugeOk w1 h1 w2 h2) :
    w2 = 220 ∧ h2 = 36 ∧ w2 ≤ 512 ∧ h2 ≤ 512 := by
  unfold gaugeOk at h
  omega

theorem strip_cost_bound (w1 h1 w2 h2 : Nat) (h : stripOk w1 h1 w2 h2) :
    packedLen w1 h1 + packedLen w2 h2 ≤ 662760 := by
  unfold stripOk at h
  obtain ⟨a, b, c, d, e⟩ := h
  unfold packedLen stride
  subst c; subst d; subst e
  omega

theorem gauge_cost (w1 h1 w2 h2 : Nat) (h : gaugeOk w1 h1 w2 h2) :
    packedLen w1 h1 + packedLen w2 h2 = 39600 := by
  unfold gaugeOk at h
  obtain ⟨a, b, c, d⟩ := h
  subst a; subst b; subst c; subst d
  decide

/-- Total packed cost with nine gauges stays inside Gekko's 16 MiB budget. -/
theorem total_cost_bound : 662760 + 11 * 39600 = 1098360 ∧ 1098360 ≤ 16777216 := by
  decide

/-- Every row of an active image ends inside its buffer. -/
theorem row_end_in_buffer (w h y : Nat) (hy : y < h) :
    y * stride w + stride w ≤ packedLen w h := by
  unfold packedLen
  have h1 : (y + 1) * stride w ≤ h * stride w := Nat.mul_le_mul_right _ hy
  have h2 : (y + 1) * stride w = y * stride w + stride w := by
    rw [Nat.add_mul, Nat.one_mul]
  have h3 : stride w * h = h * stride w := Nat.mul_comm _ _
  rw [h3, ← h2]
  exact h1

/-- The sum of per-bar costs over a list of at most nine gauges. -/
def barsCost : List Unit → Nat
  | [] => 0
  | _ :: t => 39600 + barsCost t

theorem bars_cost_eq (l : List Unit) : barsCost l = 39600 * l.length := by
  induction l with
  | nil => rfl
  | cons _ t ih =>
    show 39600 + barsCost t = 39600 * (t.length + 1)
    rw [ih]
    omega

theorem bars_cost_bound (l : List Unit) (h : l.length ≤ 11) : barsCost l ≤ 435600 := by
  rw [bars_cost_eq]
  omega

/-! ### Publication revisions -/

def maxU64 : Nat := 18446744073709551615

/-- Attach starts at the returned lifetime; replacement succeeds below max. -/
def replace (rev : Nat) : Option Nat :=
  if rev < maxU64 then some (rev + 1) else none

theorem replace_increases (rev r : Nat) (h : replace rev = some r) : rev < r := by
  unfold replace at h
  by_cases c : rev < maxU64
  · rw [ite_eq_left c] at h
    have : rev + 1 = r := Option.some.inj h
    omega
  · rw [ite_eq_right c] at h
    cases h

theorem replace_no_wrap (rev : Nat) (hr : rev ≤ maxU64) (h : replace rev = none) :
    rev = maxU64 := by
  unfold replace at h
  by_cases c : rev < maxU64
  · rw [ite_eq_left c] at h
    cases h
  · omega

/-- A successful replacement never returns to the previous revision, so content
    reversal (A to B to A) cannot revive an earlier route. -/
theorem replace_never_returns (rev r : Nat) (h : replace rev = some r) : r ≠ rev := by
  have := replace_increases rev r h
  omega

/-! ### Routing -/

structure Tok where
  slot : Nat
  lifetime : Nat
  revision : Nat
  inst : Nat
  gen : Nat

inductive Verdict where
  | ok | staleHandle | staleRevision | foreign | staleGen | closed | unknown | disabled
  deriving DecidableEq

/-- `kind`: 0 separator, 1 text, 2 gauge, 3 command, 4 check. `closed` and
    `enabled` are zero or nonzero flags. -/
def route (b : Tok) (evSlot evLife evRev : Nat) (inst gen : Nat) (closed : Nat)
    (count id kind : Nat) (enabled : Nat) : Verdict :=
  if evSlot ≠ b.slot ∨ evLife = 0 ∨ evLife ≠ b.lifetime then .staleHandle
  else if evRev = 0 ∨ evRev ≠ b.revision then .staleRevision
  else if inst ≠ b.inst then .foreign
  else if gen ≠ b.gen then .staleGen
  else if closed ≠ 0 then .closed
  else if id = 0 ∨ count < id ∨ kind = 0 then .unknown
  else if (kind ≠ 3 ∧ kind ≠ 4) ∨ enabled = 0 then .disabled
  else .ok

/-- Acceptance exactly when every condition holds. -/
theorem route_ok_iff (b : Tok) (evSlot evLife evRev inst gen : Nat) (closed : Nat)
    (count id kind : Nat) (enabled : Nat) :
    route b evSlot evLife evRev inst gen closed count id kind enabled = .ok ↔
      (evSlot = b.slot ∧ evLife ≠ 0 ∧ evLife = b.lifetime ∧ evRev ≠ 0 ∧
        evRev = b.revision ∧ inst = b.inst ∧ gen = b.gen ∧ closed = 0 ∧
        id ≠ 0 ∧ id ≤ count ∧ (kind = 3 ∨ kind = 4) ∧ enabled ≠ 0) := by
  unfold route
  by_cases h1 : (evSlot ≠ b.slot ∨ evLife = 0 ∨ evLife ≠ b.lifetime)
  · rw [ite_eq_left h1]
    constructor
    · intro h; cases h
    · intro h; exfalso; omega
  rw [ite_eq_right h1]
  by_cases h2 : (evRev = 0 ∨ evRev ≠ b.revision)
  · rw [ite_eq_left h2]
    constructor
    · intro h; cases h
    · intro h; exfalso; omega
  rw [ite_eq_right h2]
  by_cases h3 : (inst ≠ b.inst)
  · rw [ite_eq_left h3]
    constructor
    · intro h; cases h
    · intro h; exfalso; omega
  rw [ite_eq_right h3]
  by_cases h4 : (gen ≠ b.gen)
  · rw [ite_eq_left h4]
    constructor
    · intro h; cases h
    · intro h; exfalso; omega
  rw [ite_eq_right h4]
  by_cases h5 : (closed ≠ 0)
  · rw [ite_eq_left h5]
    constructor
    · intro h; cases h
    · intro h; exfalso; omega
  rw [ite_eq_right h5]
  by_cases h6 : (id = 0 ∨ count < id ∨ kind = 0)
  · rw [ite_eq_left h6]
    constructor
    · intro h; cases h
    · intro h; exfalso; omega
  rw [ite_eq_right h6]
  by_cases h7 : ((kind ≠ 3 ∧ kind ≠ 4) ∨ enabled = 0)
  · rw [ite_eq_left h7]
    constructor
    · intro h; cases h
    · intro h; exfalso; omega
  rw [ite_eq_right h7]
  constructor
  · intro _; omega
  · intro _; rfl

/-- A stale revision, instance or generation never yields `ok`. -/
theorem stale_never_ok (b : Tok) (evSlot evLife evRev inst gen : Nat) (closed : Nat)
    (count id kind : Nat) (enabled : Nat)
    (h : evRev ≠ b.revision ∨ inst ≠ b.inst ∨ gen ≠ b.gen) :
    route b evSlot evLife evRev inst gen closed count id kind enabled ≠ .ok := by
  intro e
  have := (route_ok_iff b evSlot evLife evRev inst gen closed count id kind enabled).1 e
  omega

theorem closed_never_ok (b : Tok) (evSlot evLife evRev inst gen : Nat)
    (count id kind : Nat) (enabled : Nat) :
    route b evSlot evLife evRev inst gen 1 count id kind enabled ≠ .ok := by
  intro e
  have := (route_ok_iff b evSlot evLife evRev inst gen 1 count id kind enabled).1 e
  omega

/-- An unknown kind (code ≥ 5), a separator, text or gauge never yields `ok`,
    whatever the enabled flag says (matches `route` in portable/host.odin). -/
theorem non_action_never_ok (b : Tok) (evSlot evLife evRev inst gen : Nat) (closed : Nat)
    (count id kind : Nat) (enabled : Nat) (h : kind ≠ 3 ∧ kind ≠ 4) :
    route b evSlot evLife evRev inst gen closed count id kind enabled ≠ .ok := by
  intro e
  have := (route_ok_iff b evSlot evLife evRev inst gen closed count id kind enabled).1 e
  omega

theorem unknown_kind_never_ok (b : Tok) (evSlot evLife evRev inst gen : Nat) (closed : Nat)
    (count id : Nat) (kind : Nat) (enabled : Nat) (h : 5 ≤ kind) :
    route b evSlot evLife evRev inst gen closed count id kind enabled ≠ .ok :=
  non_action_never_ok b evSlot evLife evRev inst gen closed count id kind enabled
    ⟨by omega, by omega⟩

end TrayHost
