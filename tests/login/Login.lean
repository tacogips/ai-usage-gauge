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
  deriving DecidableEq

-- Raw OS status is signed: negative values (e.g. -1) are unavailable.
def mapStatus : Int → Login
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

-- `eligible`/`callbacks`/`stopping` fold the host guards; `got` is the result
-- of the single mutation (`.unavailable` for a NO return or an NSError) and
-- `rb` is the independent status read after the attempt. They are independent
-- inputs, so `got ≠ rb` (.unconfirmed) is reachable. As in login_darwin.odin,
-- a write returns the readback `rb` for every verdict.
def request (eligible callbacks stopping : Bool) (pre : Login) (on : Bool)
    (got rb : Login) : Outcome :=
  if eligible = false ∨ callbacks = false ∨ stopping = true then ⟨.unavailable, .unavailable, 0⟩
  else match plan pre on with
    | .reject => if pre = .approval then ⟨.pending, .approval, 0⟩ else ⟨.unavailable, .unavailable, 0⟩
    | .observe => ⟨.confirmed, pre, 0⟩
    | .write => ⟨verdict on got rb, rb, 1⟩

-- Raw statuses beyond NotFound (3) are unavailable.
theorem status_unknown (n : Int) : n < 0 ∨ 3 ≤ n → mapStatus n = .unavailable := by
  intro h
  unfold mapStatus
  split <;> first | rfl | omega

theorem status_negative_one : mapStatus (-1) = .unavailable := by decide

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
theorem rejected_guard_no_write : ∀ (e c s : Bool) (pre : Login) (on : Bool) (got rb : Login),
    (e = false ∨ c = false ∨ s = true) →
    (request e c s pre on got rb).writes = 0 ∧
    (request e c s pre on got rb).kind = Kind.unavailable := by
  intro e c s pre on got rb
  cases e <;> cases c <;> cases s <;> cases pre <;> cases on <;> cases got <;> cases rb <;> decide

-- At most one write per request.
theorem writes_le_one : ∀ (e c s : Bool) (pre : Login) (on : Bool) (got rb : Login),
    (request e c s pre on got rb).writes ≤ 1 := by
  intro e c s pre on got rb
  cases e <;> cases c <;> cases s <;> cases pre <;> cases on <;> cases got <;> cases rb <;> decide

-- A write happens only on a valid transition.
theorem write_implies_valid : ∀ (e c s : Bool) (pre : Login) (on : Bool) (got rb : Login),
    (request e c s pre on got rb).writes = 1 →
    (pre = .off ∧ on = true) ∨ (pre = .on ∧ on = false) := by
  intro e c s pre on got rb
  cases e <;> cases c <;> cases s <;> cases pre <;> cases on <;> cases got <;> cases rb <;> decide

-- Confirmation after a write implies the API reported success and the
-- independent status equals the request.
theorem confirmed_implies_matching : ∀ (e c s : Bool) (pre : Login) (on : Bool) (got rb : Login),
    (request e c s pre on got rb).kind = Kind.confirmed →
    (request e c s pre on got rb).writes = 1 →
    rb = want on ∧ got = rb ∧ got ≠ .unavailable := by
  intro e c s pre on got rb
  cases e <;> cases c <;> cases s <;> cases pre <;> cases on <;> cases got <;> cases rb <;> decide

-- Pending after a write only follows an opt-in that observes Requires_Approval.
theorem pending_only_after_optin : ∀ (e c s : Bool) (pre : Login) (on : Bool) (got rb : Login),
    (request e c s pre on got rb).kind = Kind.pending →
    (request e c s pre on got rb).writes = 1 →
    on = true ∧ rb = .approval ∧ got = rb := by
  intro e c s pre on got rb
  cases e <;> cases c <;> cases s <;> cases pre <;> cases on <;> cases got <;> cases rb <;> decide

-- A failed API call (got = unavailable) is never success, even when the readback matches.
theorem failure_never_success : ∀ (e c s : Bool) (pre : Login) (on : Bool) (got rb : Login),
    got = .unavailable →
    (request e c s pre on got rb).writes = 1 →
    (request e c s pre on got rb).kind = Kind.unavailable := by
  intro e c s pre on got rb
  cases e <;> cases c <;> cases s <;> cases pre <;> cases on <;> cases got <;> cases rb <;> decide

-- Unconfirmed is never reported as success and carries the readback `rb`
-- (as login_darwin.odin returns it); it is reachable with got ≠ rb.
theorem unconfirmed_returns_readback : ∀ (e c s : Bool) (pre : Login) (on : Bool) (got rb : Login),
    (request e c s pre on got rb).kind = Kind.unconfirmed →
    (request e c s pre on got rb).login = rb ∧ (request e c s pre on got rb).writes = 1 := by
  intro e c s pre on got rb
  cases e <;> cases c <;> cases s <;> cases pre <;> cases on <;> cases got <;> cases rb <;> decide

-- Reachable .unconfirmed witness: write succeeded (got = on) but readback differs.
theorem unconfirmed_reachable :
    request true true false .off true .on .off = ⟨.unconfirmed, .off, 1⟩ := by decide

-- Guard rejections and plain failures keep no login value.
theorem rejected_guard_login : ∀ (e c s : Bool) (pre : Login) (on : Bool) (got rb : Login),
    (e = false ∨ c = false ∨ s = true) →
    (request e c s pre on got rb).login = .unavailable := by
  intro e c s pre on got rb
  cases e <;> cases c <;> cases s <;> cases pre <;> cases on <;> cases got <;> cases rb <;> decide

-- Observation and approval/unavailable states never write, with or without guards.
theorem no_write_without_plan : ∀ (e c s : Bool) (pre : Login) (on : Bool) (got rb : Login),
    plan pre on ≠ .write → (request e c s pre on got rb).writes = 0 := by
  intro e c s pre on got rb
  cases e <;> cases c <;> cases s <;> cases pre <;> cases on <;> cases got <;> cases rb <;> decide

end GaugeLogin
