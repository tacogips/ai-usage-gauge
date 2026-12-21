namespace GaugeLogin

-- Decision logic of odin/gauge_app/app/login_darwin.odin (no FFI). Every
-- theorem is closed by exhausting the finite input space.
inductive Login | off | on | approval | unavailable
  deriving DecidableEq, Repr

inductive Plan | reject | observe | write
  deriving DecidableEq, Repr

inductive Kind | unavailable | unconfirmed | confirmed | pending
  deriving DecidableEq, Repr

structure Outcome where
  kind : Kind
  login : Login
  writes : Nat

def mapStatus : Nat → Login
  | 0 => .off
  | 1 => .on
  | 2 => .approval
  | _ => .unavailable

def plan : Login → Bool → Plan
  | .off, true => .write
  | .off, false => .observe
  | .on, true => .observe
  | .on, false => .write
  | _, _ => .reject

def want (on : Bool) : Login := if on then .on else .off

def verdict (on : Bool) (got rb : Login) : Kind :=
  if got = .unavailable then .unavailable
  else if got ≠ rb then .unconfirmed
  else if rb = want on then .confirmed
  else if on = true ∧ rb = .approval then .pending
  else .unconfirmed

-- `eligible`/`callbacks`/`stopping` fold the host guards; `apiOk` is the
-- result of the single mutation (false for a NO return or an NSError);
-- `after` is the independent status read after the attempt.
def request (eligible callbacks stopping : Bool) (pre : Login) (on : Bool)
    (apiOk : Bool) (after : Login) : Outcome :=
  if eligible = false ∨ callbacks = false ∨ stopping = true then ⟨.unavailable, .unavailable, 0⟩
  else match plan pre on with
    | .reject => if pre = .approval then ⟨.pending, .approval, 0⟩ else ⟨.unavailable, .unavailable, 0⟩
    | .observe => ⟨.confirmed, pre, 0⟩
    | .write =>
      let got := if apiOk then after else .unavailable
      let k := verdict on got after
      ⟨k, if k = .confirmed ∨ k = .pending then after else .unavailable, 1⟩

-- Raw statuses beyond NotFound (3) are unavailable.
theorem status_unknown (n : Nat) : mapStatus (n + 3) = .unavailable := rfl

-- Writes are planned only for Off->On and On->Off.
theorem plan_write_iff : ∀ (p : Login) (on : Bool),
    plan p on = .write → (p = .off ∧ on = true) ∨ (p = .on ∧ on = false) := by
  intro p on
  cases p <;> cases on <;> decide

theorem approval_unavailable_never_write : ∀ (on : Bool),
    plan .approval on = .reject ∧ plan .unavailable on = .reject := by
  intro on
  cases on <;> decide

-- Every host guard rejects without a write, for every status.
theorem rejected_guard_no_write : ∀ (e c s : Bool) (pre : Login) (on ok : Bool) (after : Login),
    (e = false ∨ c = false ∨ s = true) →
    (request e c s pre on ok after).writes = 0 ∧
    (request e c s pre on ok after).kind = Kind.unavailable := by
  intro e c s pre on ok after
  cases e <;> cases c <;> cases s <;> cases pre <;> cases on <;> cases ok <;> cases after <;> decide

-- At most one write per request.
theorem writes_le_one : ∀ (e c s : Bool) (pre : Login) (on ok : Bool) (after : Login),
    (request e c s pre on ok after).writes ≤ 1 := by
  intro e c s pre on ok after
  cases e <;> cases c <;> cases s <;> cases pre <;> cases on <;> cases ok <;> cases after <;> decide

-- A write happens only on a valid transition.
theorem write_implies_valid : ∀ (e c s : Bool) (pre : Login) (on ok : Bool) (after : Login),
    (request e c s pre on ok after).writes = 1 →
    (pre = .off ∧ on = true) ∨ (pre = .on ∧ on = false) := by
  intro e c s pre on ok after
  cases e <;> cases c <;> cases s <;> cases pre <;> cases on <;> cases ok <;> cases after <;> decide

-- Confirmation after a write implies the API reported success and the
-- independent status equals the request.
theorem confirmed_implies_matching : ∀ (e c s : Bool) (pre : Login) (on ok : Bool) (after : Login),
    (request e c s pre on ok after).kind = Kind.confirmed →
    (request e c s pre on ok after).writes = 1 →
    after = want on ∧ ok = true := by
  intro e c s pre on ok after
  cases e <;> cases c <;> cases s <;> cases pre <;> cases on <;> cases ok <;> cases after <;> decide

-- Pending after a write only follows an opt-in that observes Requires_Approval.
theorem pending_only_after_optin : ∀ (e c s : Bool) (pre : Login) (on ok : Bool) (after : Login),
    (request e c s pre on ok after).kind = Kind.pending →
    (request e c s pre on ok after).writes = 1 →
    on = true ∧ after = .approval := by
  intro e c s pre on ok after
  cases e <;> cases c <;> cases s <;> cases pre <;> cases on <;> cases ok <;> cases after <;> decide

-- A failed API call is never success, even when the readback matches.
theorem failure_never_success : ∀ (e c s : Bool) (pre : Login) (on : Bool) (after : Login),
    (request e c s pre on false after).writes = 1 →
    (request e c s pre on false after).kind = Kind.unavailable := by
  intro e c s pre on after
  cases e <;> cases c <;> cases s <;> cases pre <;> cases on <;> cases after <;> decide

-- Rejection preserves the display: unavailable/unconfirmed carry no login,
-- so the host keeps its prior value.
theorem rejection_preserves : ∀ (e c s : Bool) (pre : Login) (on ok : Bool) (after : Login),
    ((request e c s pre on ok after).kind = Kind.unavailable ∨
     (request e c s pre on ok after).kind = Kind.unconfirmed) →
    (request e c s pre on ok after).login = .unavailable := by
  intro e c s pre on ok after
  cases e <;> cases c <;> cases s <;> cases pre <;> cases on <;> cases ok <;> cases after <;> decide

-- Observation and approval/unavailable states never write, with or without guards.
theorem no_write_without_plan : ∀ (e c s : Bool) (pre : Login) (on ok : Bool) (after : Login),
    plan pre on ≠ .write → (request e c s pre on ok after).writes = 0 := by
  intro e c s pre on ok after
  cases e <;> cases c <;> cases s <;> cases pre <;> cases on <;> cases ok <;> cases after <;> decide

end GaugeLogin
