/-!
Independent mathematical contracts and proofs for `odin/gauge_app`.

Everything below is stated over mathematical naturals, integers, lists, finite
tuples and explicit state transitions using Lean 4 stdlib only, with zero
`sorry`, zero postulates, zero custom axioms and no Odin runtime imports.

The theorems establish the formal obligations of `odin/gauge_app/design.md` (G6):

1. Coordinator state machine (`step`, `WellFormed`):
   - Inductive invariant preservation across all events (`Start`, `Due`, `Refresh`,
     `EditQuery`, `EditDisplay`, `Cancel`, `Complete`, `Offer`, `Ack`, `Reject`, `Quit`).
   - Only the current live, uncanceled, current-epoch job can advance `acceptedDataJob`.
   - Canceled jobs and stale epochs never advance data; stale errors never overwrite status.
   - Duplicate or mismatched completions are strictly inert (no busy release, no dispatch,
     no state mutation).
   - `Quit` is absorbing for dispatch, publication, offers, and data advancement over
     arbitrary finite event traces.
   - One pending bit suffices: any burst of `Refresh` events while busy coalesces to one
     pending bit and dispatches at most one follow-up job on completion.
   - `Cancel` clears preexisting pending work while a subsequent `Refresh` requeues cleanly.
   - Presentation-only `EditDisplay` never advances `acceptedDataJob` or mutates job slots.
   - Single-flight presentation offers have strictly increasing revisions (`acceptedRevision < rev`)
     and recurrent offer rejection halts admission cleanly.
2. Checked `(UTC day, agent)` cell folding (`foldCells`):
   - Duplicate-free `(day, agent)` keys.
   - Exact conservation of all four token lanes (`input`, `output`, `creation`, `read`),
     `totalTokens`, picodollar `cost`, and `estimated` disjunction across all rows.
   - Exact conservation for daily-mode `today == active` filtered sums.
   - Strict cardinality bound `(foldCells rows).length ≤ 90 ≤ 256` whenever `day < 30`,
     eliminating truncation at `resident_app.MAX_SESSIONS`.
   - Per-cell fixed-width (`u64` / 96-bit) overflow-free representability from grand totals.
3. Settings validation, tray mask normalization, and atomic patch application:
   - Pie masks are always nonempty and free of legacy bits (`1<<3`, `1<<6`); ratio masks
     preserve empty selection and strip legacy bits.
   - Valid USD budgets (`0.01..=999999.99`, 2 decimals) are positive and fit in 96-bit
     picodollars.
   - Atomic settings patches commit all edited fields iff validation passes and leave prior
     settings untouched otherwise.
4. 37-day UTC calendar table coverage:
   - `[today - 29, today + 8)` covers the 30-day selected range, the daily active interval,
     and every UTC weekly active interval `[weekStart, weekStart + 7)`.
5. Executable G6/G2 vectors ready for Odin differential checks.

Scope note: these proofs certify the pure mathematical models and decision
contracts; they do not certify OS file locking, POSIX threads, AppKit/Gekko
rendering, disk I/O, or Odin compiler code generation.

Run with:
  `mise exec -- .raven/raven lean prove odin/gauge_app/proofs/Verified.lean`
-/

namespace GaugeApp

/-! ### 1. Coordinator State Machine & Lifecycle Fencing (G6) -/

inductive Outcome where
  | ok
  | err
  | canceled
  deriving DecidableEq, Repr

inductive DisplayStatus where
  | loading
  | ready
  | error
  | canceled
  deriving DecidableEq, Repr

inductive PublishKind where
  | none
  | loading
  | ready
  | error
  | canceled
  deriving DecidableEq, Repr

def publishOfStatus : DisplayStatus → PublishKind
  | .loading  => .loading
  | .ready    => .ready
  | .error    => .error
  | .canceled => .canceled

structure State where
  stopping         : Bool
  busy             : Bool
  pending          : Bool
  canceled         : Bool
  settingsEpoch    : Nat
  issuedJob        : Nat
  runningEpoch     : Nat
  lastConsumedJob  : Nat
  acceptedDataJob  : Nat
  issuedRevision   : Nat
  acceptedRevision : Nat
  outstandingOffer : Nat
  errorRetryUsed   : Bool
  hasSuccess       : Bool
  status           : DisplayStatus
  maxId            : Nat
  deriving DecidableEq, Repr

inductive Event where
  | start
  | due
  | refresh
  | editQuery
  | editDisplay
  | cancel
  | complete (id epoch : Nat) (outcome : Outcome)
  | offer
  | ack (rev : Nat)
  | reject (rev : Nat)
  | quit
  deriving DecidableEq, Repr

structure Effects where
  dispatch      : Bool := false
  dispatchId    : Nat := 0
  dispatchEpoch : Nat := 0
  signalStop    : Bool := false
  retireResult  : Bool := false
  publish       : PublishKind := .none
  offerRev      : Nat := 0
  stop          : Bool := false
  deriving DecidableEq, Repr

def Effects.none : Effects := {}

def checkedSucc (x cap : Nat) : Option Nat :=
  if x < cap then some (x + 1) else none

def initState (maxId : Nat := 2^64 - 1) : State :=
  { stopping         := false
    busy             := false
    pending          := false
    canceled         := false
    settingsEpoch    := 1
    issuedJob        := 0
    runningEpoch     := 0
    lastConsumedJob  := 0
    acceptedDataJob  := 0
    issuedRevision   := 1
    acceptedRevision := 1
    outstandingOffer := 0
    errorRetryUsed   := false
    hasSuccess       := false
    status           := .loading
    maxId            := maxId }

def WellFormed (s : State) : Prop :=
  1 ≤ s.settingsEpoch ∧
  1 ≤ s.acceptedRevision ∧
  s.acceptedRevision ≤ s.issuedRevision ∧
  s.acceptedDataJob ≤ s.lastConsumedJob ∧
  s.lastConsumedJob ≤ s.issuedJob ∧
  (s.busy = true → s.lastConsumedJob < s.issuedJob ∧ 1 ≤ s.runningEpoch ∧ s.runningEpoch ≤ s.settingsEpoch) ∧
  (s.busy = false → s.canceled = false ∧ s.lastConsumedJob = s.issuedJob) ∧
  (s.outstandingOffer = 0 ∨
    (s.outstandingOffer = s.issuedRevision ∧ s.acceptedRevision < s.outstandingOffer)) ∧
  (s.stopping = true → s.pending = false)

theorem initState_wellFormed (maxId : Nat) : WellFormed (initState maxId) := by
  simp [WellFormed, initState]

/-- Dispatch one fresh job from an idle, non-stopping state with checked ID increment. -/
def tryDispatch (s : State) (base : Effects := {}) : State × Effects :=
  match checkedSucc s.issuedJob s.maxId with
  | none =>
    ({ s with stopping := true, busy := false, pending := false, canceled := false },
     { base with stop := true })
  | some nextId =>
    ({ s with
        busy         := true
        pending      := false
        canceled     := false
        issuedJob    := nextId
        runningEpoch := s.settingsEpoch },
     { base with
        dispatch      := true
        dispatchId    := nextId
        dispatchEpoch := s.settingsEpoch })

/-- Total, allocation-free coordinator transition matching `design.md`. -/
def step (s : State) (ev : Event) : State × Effects :=
  match ev with
  | .quit =>
    if s.stopping then
      (s, Effects.none)
    else
      ({ s with stopping := true, pending := false },
       { signalStop := s.busy, stop := true })

  | .start =>
    if s.stopping then
      (s, Effects.none)
    else if s.busy then
      ({ s with pending := true }, Effects.none)
    else
      tryDispatch s

  | .due =>
    if s.stopping || s.busy then
      (s, Effects.none)
    else
      tryDispatch s

  | .refresh =>
    if s.stopping then
      (s, Effects.none)
    else if s.busy then
      ({ s with pending := true }, Effects.none)
    else
      tryDispatch s

  | .editQuery =>
    if s.stopping then
      (s, Effects.none)
    else
      match checkedSucc s.settingsEpoch s.maxId with
      | none =>
        ({ s with stopping := true, pending := false },
         { signalStop := s.busy, stop := true })
      | some nextEpoch =>
        let s1 := { s with
          settingsEpoch := nextEpoch
          hasSuccess    := false
          status        := .loading }
        if s.busy then
          ({ s1 with pending := true },
           { signalStop := true, publish := .loading })
        else
          tryDispatch s1 { publish := .loading }

  | .editDisplay =>
    if s.stopping then
      (s, Effects.none)
    else
      (s, { publish := publishOfStatus s.status })

  | .cancel =>
    if s.stopping then
      (s, Effects.none)
    else if s.busy then
      ({ s with pending := false, canceled := true, status := .canceled },
       { signalStop := true, publish := .canceled })
    else
      ({ s with pending := false }, Effects.none)

  | .complete id epoch outcome =>
    if s.busy && id == s.issuedJob && epoch == s.runningEpoch && s.lastConsumedJob < id then
      let sBase := { s with
        busy            := false
        canceled        := false
        lastConsumedJob := id }
      if s.stopping then
        (sBase, { retireResult := true })
      else
        let isCurrentLive := !s.canceled && epoch == s.settingsEpoch
        let (sData, pub) :=
          if isCurrentLive && outcome == .ok && s.acceptedDataJob < id then
            ({ sBase with
                acceptedDataJob := id
                hasSuccess      := true
                status          := .ready }, PublishKind.ready)
          else if isCurrentLive && outcome == .err then
            ({ sBase with status := .error }, PublishKind.error)
          else
            (sBase, PublishKind.none)
        let effBase : Effects := { retireResult := true, publish := pub }
        if s.pending then
          tryDispatch { sData with pending := false } effBase
        else
          (sData, effBase)
    else
      (s, Effects.none)

  | .offer =>
    if s.stopping || s.outstandingOffer != 0 then
      (s, Effects.none)
    else
      match checkedSucc s.issuedRevision s.maxId with
      | none =>
        ({ s with stopping := true, pending := false },
         { signalStop := s.busy, stop := true })
      | some nextRev =>
        ({ s with issuedRevision := nextRev, outstandingOffer := nextRev },
         { offerRev := nextRev })

  | .ack rev =>
    if s.outstandingOffer == 0 then
      (s, Effects.none)
    else if rev == s.outstandingOffer then
      ({ s with
          acceptedRevision := rev
          outstandingOffer := 0
          errorRetryUsed   := false }, Effects.none)
    else if rev == s.acceptedRevision then
      (s, Effects.none)
    else
      ({ s with stopping := true, pending := false },
       { signalStop := s.busy, stop := true })

  | .reject rev =>
    if s.outstandingOffer == 0 || rev != s.outstandingOffer then
      (s, Effects.none)
    else if s.stopping then
      ({ s with outstandingOffer := 0 }, Effects.none)
    else if !s.errorRetryUsed then
      ({ s with
          outstandingOffer := 0
          errorRetryUsed   := true
          status           := .error },
       { publish := .error })
    else
      ({ s with
          outstandingOffer := 0
          stopping         := true
          pending          := false },
       { signalStop := s.busy, stop := true })

/-- Execute a finite sequence of events starting from `s`. -/
def runTrace (s : State) : List Event → State
  | [] => s
  | ev :: rest => runTrace (step s ev).1 rest

private theorem tryDispatch_wellFormed (s : State) (base : Effects)
    (hwf : WellFormed s) (hnotBusy : s.busy = false) :
    WellFormed (tryDispatch s base).1 := by
  rcases hwf with ⟨hEp, hAccR, hAccLeIssR, hAccLeCons, hConsLeIss, _, hIdle, hOff, _⟩
  have ⟨_, hConsEq⟩ := hIdle hnotBusy
  unfold tryDispatch checkedSucc
  by_cases hlt : s.issuedJob < s.maxId
  · simp only [hlt, ite_true, WellFormed]
    refine ⟨hEp, hAccR, hAccLeIssR, hAccLeCons, by omega, ?_, ?_, hOff, ?_⟩
    · intro _; exact ⟨by omega, hEp, Nat.le_refl _⟩
    · intro h; cases h
    · intro _; trivial
  · simp only [hlt, ite_false, WellFormed]
    refine ⟨hEp, hAccR, hAccLeIssR, hAccLeCons, hConsLeIss, ?_, ?_, hOff, ?_⟩
    · intro h; cases h
    · intro _; exact ⟨trivial, hConsEq⟩
    · intro _; trivial

private theorem tryDispatch_acceptedDataJob (s : State) (base : Effects) :
    (tryDispatch s base).1.acceptedDataJob = s.acceptedDataJob := by
  unfold tryDispatch checkedSucc
  by_cases hlt : s.issuedJob < s.maxId <;> simp [hlt]

private theorem tryDispatch_status (s : State) (base : Effects) :
    (tryDispatch s base).1.status = s.status := by
  unfold tryDispatch checkedSucc
  by_cases hlt : s.issuedJob < s.maxId <;> simp [hlt]

private theorem tryDispatch_lastConsumedJob (s : State) (base : Effects) :
    (tryDispatch s base).1.lastConsumedJob = s.lastConsumedJob := by
  unfold tryDispatch checkedSucc
  by_cases hlt : s.issuedJob < s.maxId <;> simp [hlt]

/-- Core inductive invariant theorem: every coordinator step preserves `WellFormed`. -/
theorem step_preserves_wellFormed (s : State) (ev : Event) (hwf : WellFormed s) :
    WellFormed (step s ev).1 := by
  rcases hwf with ⟨hEp, hAccR, hAccLeIssR, hAccLeCons, hConsLeIss, hBusy, hIdle, hOff, hStop⟩
  have hwf0 : WellFormed s :=
    ⟨hEp, hAccR, hAccLeIssR, hAccLeCons, hConsLeIss, hBusy, hIdle, hOff, hStop⟩
  cases ev with
  | quit =>
    cases hst : s.stopping
    · simp [step, hst, WellFormed]
      exact ⟨hEp, hAccR, hAccLeIssR, hAccLeCons, hConsLeIss, hBusy, hIdle, hOff⟩
    · simp [step, hst]; exact hwf0
  | start =>
    cases hst : s.stopping
    · cases hb : s.busy
      · simp [step, hst, hb]
        exact tryDispatch_wellFormed s {} hwf0 hb
      · simp [step, hst, hb, WellFormed]
        have ⟨h1, h2, h3⟩ := hBusy hb
        exact ⟨hEp, hAccR, hAccLeIssR, hAccLeCons, hConsLeIss, ⟨h1, h2, h3⟩, hOff⟩
    · simp [step, hst]; exact hwf0
  | due =>
    cases hst : s.stopping
    · cases hb : s.busy
      · simp [step, hst, hb]
        exact tryDispatch_wellFormed s {} hwf0 hb
      · simp [step, hst, hb]; exact hwf0
    · simp [step, hst]; exact hwf0
  | refresh =>
    cases hst : s.stopping
    · cases hb : s.busy
      · simp [step, hst, hb]
        exact tryDispatch_wellFormed s {} hwf0 hb
      · simp [step, hst, hb, WellFormed]
        have ⟨h1, h2, h3⟩ := hBusy hb
        exact ⟨hEp, hAccR, hAccLeIssR, hAccLeCons, hConsLeIss, ⟨h1, h2, h3⟩, hOff⟩
    · simp [step, hst]; exact hwf0
  | editQuery =>
    cases hst : s.stopping
    · simp only [step, hst, Bool.false_eq_true, ite_false, checkedSucc]
      by_cases hlt : s.settingsEpoch < s.maxId
      · simp only [hlt, ite_true]
        cases hb : s.busy
        · simp only [Bool.false_eq_true, ite_false]
          have hwf1 : WellFormed { s with stopping := false, busy := false, settingsEpoch := s.settingsEpoch + 1, hasSuccess := false, status := .loading } := by
            simp [WellFormed]
            have ⟨hnc, hceq⟩ := hIdle hb
            exact ⟨hAccR, hAccLeIssR, hAccLeCons, hConsLeIss, ⟨hnc, hceq⟩, hOff⟩
          exact tryDispatch_wellFormed _ _ hwf1 rfl
        · simp [WellFormed]
          have ⟨h1, h2, h3⟩ := hBusy hb
          exact ⟨hAccR, hAccLeIssR, hAccLeCons, hConsLeIss, ⟨h1, h2, by omega⟩, hOff⟩
      · simp [hlt, WellFormed]
        exact ⟨hEp, hAccR, hAccLeIssR, hAccLeCons, hConsLeIss, hBusy, hIdle, hOff⟩
    · simp [step, hst]; exact hwf0
  | editDisplay =>
    cases hst : s.stopping <;> simp [step, hst] <;> exact hwf0
  | cancel =>
    cases hst : s.stopping
    · cases hb : s.busy
      · simp [step, hst, hb, WellFormed]
        have ⟨hnc, hceq⟩ := hIdle hb
        exact ⟨hEp, hAccR, hAccLeIssR, hAccLeCons, hConsLeIss, ⟨hnc, hceq⟩, hOff⟩
      · simp [step, hst, hb, WellFormed]
        have ⟨h1, h2, h3⟩ := hBusy hb
        exact ⟨hEp, hAccR, hAccLeIssR, hAccLeCons, hConsLeIss, ⟨h1, h2, h3⟩, hOff⟩
    · simp [step, hst]; exact hwf0
  | complete id epoch outcome =>
    by_cases hmatch : (s.busy && (id == s.issuedJob) && (epoch == s.runningEpoch) && decide (s.lastConsumedJob < id)) = true
    · have hmatch' := hmatch
      simp only [Bool.and_eq_true, beq_iff_eq, decide_eq_true_eq] at hmatch'
      rcases hmatch' with ⟨⟨⟨_, hid⟩, hepoch⟩, _⟩
      subst hid; subst hepoch
      have hBaseWF : ∀ (stFlag : Bool) (acc' : Nat) (hs' : Bool) (st' : DisplayStatus) (p' : Bool),
          acc' ≤ s.issuedJob → (stFlag = true → p' = false) →
          WellFormed { s with
            stopping := stFlag, busy := false, canceled := false, lastConsumedJob := s.issuedJob,
            acceptedDataJob := acc', hasSuccess := hs', status := st', pending := p' } := by
        intro stFlag acc' hs' st' p' hacc hp'
        refine ⟨hEp, hAccR, hAccLeIssR, hacc, Nat.le_refl _, ?_, ?_, hOff, hp'⟩
        · intro h; cases h
        · intro _; exact ⟨rfl, rfl⟩
      cases hst : s.stopping
      · simp only [step, hmatch, hst, Bool.false_eq_true, ite_true, ite_false]
        by_cases h1 : ((!s.canceled && (s.runningEpoch == s.settingsEpoch)) && (outcome == .ok) && decide (s.acceptedDataJob < s.issuedJob)) = true
        · simp only [h1, ite_true]
          cases hp : s.pending
          · simp only [Bool.false_eq_true, ite_false]
            exact hBaseWF false s.issuedJob true .ready false (Nat.le_refl _) (fun h => by cases h)
          · simp only [ite_true]
            exact tryDispatch_wellFormed _ _ (hBaseWF false s.issuedJob true .ready false (Nat.le_refl _) (fun h => by cases h)) rfl
        · have h1F : ((!s.canceled && (s.runningEpoch == s.settingsEpoch)) && (outcome == .ok) && decide (s.acceptedDataJob < s.issuedJob)) = false := Bool.eq_false_iff.mpr h1
          simp only [h1F, Bool.false_eq_true, ite_false]
          by_cases h2 : ((!s.canceled && (s.runningEpoch == s.settingsEpoch)) && (outcome == .err)) = true
          · simp only [h2, ite_true]
            cases hp : s.pending
            · simp only [Bool.false_eq_true, ite_false]
              exact hBaseWF false s.acceptedDataJob s.hasSuccess .error false (Nat.le_trans hAccLeCons hConsLeIss) (fun h => by cases h)
            · simp only [ite_true]
              exact tryDispatch_wellFormed _ _ (hBaseWF false s.acceptedDataJob s.hasSuccess .error false (Nat.le_trans hAccLeCons hConsLeIss) (fun h => by cases h)) rfl
          · have h2F : ((!s.canceled && (s.runningEpoch == s.settingsEpoch)) && (outcome == .err)) = false := Bool.eq_false_iff.mpr h2
            simp only [h2F, Bool.false_eq_true, ite_false]
            cases hp : s.pending
            · simp only [Bool.false_eq_true, ite_false]
              exact hBaseWF false s.acceptedDataJob s.hasSuccess s.status false (Nat.le_trans hAccLeCons hConsLeIss) (fun h => by cases h)
            · simp only [ite_true]
              exact tryDispatch_wellFormed _ _ (hBaseWF false s.acceptedDataJob s.hasSuccess s.status false (Nat.le_trans hAccLeCons hConsLeIss) (fun h => by cases h)) rfl
      · simp only [step, hmatch, hst, ite_true]
        exact hBaseWF true s.acceptedDataJob s.hasSuccess s.status s.pending (Nat.le_trans hAccLeCons hConsLeIss) (fun _ => hStop hst)
    · simp [step, hmatch]; exact hwf0
  | offer =>
    cases hst : s.stopping
    · by_cases hoff0 : s.outstandingOffer = 0
      · simp only [step, hst, hoff0, bne_self_eq_false, Bool.or_false, Bool.false_eq_true, ite_false, checkedSucc]
        by_cases hlt : s.issuedRevision < s.maxId
        · simp only [hlt, ite_true, WellFormed]
          refine ⟨hEp, hAccR, by omega, hAccLeCons, hConsLeIss, hBusy, hIdle, Or.inr ⟨trivial, by omega⟩, ?_⟩
          intro h; cases h
        · simp [hlt, WellFormed]
          exact ⟨hEp, hAccR, hAccLeIssR, hAccLeCons, hConsLeIss, hBusy, hIdle⟩
      · have hne : (s.outstandingOffer != 0) = true := bne_iff_ne.mpr hoff0
        simp [step, hst, hne]; exact hwf0
    · simp [step, hst]; exact hwf0
  | ack rev =>
    by_cases h0 : s.outstandingOffer = 0
    · simp [step, h0]; exact hwf0
    · have h0b : (s.outstandingOffer == 0) = false := beq_false_of_ne h0
      have hOffMatch : s.outstandingOffer = s.issuedRevision ∧ s.acceptedRevision < s.outstandingOffer := by
        rcases hOff with hz | hm
        · exact absurd hz h0
        · exact hm
      by_cases heq : rev = s.outstandingOffer
      · subst heq
        simp only [step, h0b, beq_self_eq_true, Bool.false_eq_true, ite_false, ite_true, WellFormed]
        exact ⟨hEp, by omega, by omega, hAccLeCons, hConsLeIss, hBusy, hIdle, Or.inl trivial, hStop⟩
      · have heqb : (rev == s.outstandingOffer) = false := beq_false_of_ne heq
        by_cases hacc : rev = s.acceptedRevision
        · subst hacc
          simp [step, h0b, heqb]; exact hwf0
        · have haccb : (rev == s.acceptedRevision) = false := beq_false_of_ne hacc
          simp [step, h0b, heqb, haccb, WellFormed]
          exact ⟨hEp, hAccR, hAccLeIssR, hAccLeCons, hConsLeIss, hBusy, hIdle, hOff⟩
  | reject rev =>
    by_cases hskip : (s.outstandingOffer == 0 || rev != s.outstandingOffer) = true
    · simp [step, hskip]; exact hwf0
    · have hskipF : (s.outstandingOffer == 0 || rev != s.outstandingOffer) = false := Bool.eq_false_iff.mpr hskip
      cases hst : s.stopping
      · cases hret : s.errorRetryUsed
        · simp [step, hskipF, hst, hret, WellFormed]
          exact ⟨hEp, hAccR, hAccLeIssR, hAccLeCons, hConsLeIss, hBusy, hIdle⟩
        · simp [step, hskipF, hst, hret, WellFormed]
          exact ⟨hEp, hAccR, hAccLeIssR, hAccLeCons, hConsLeIss, hBusy, hIdle⟩
      · simp [step, hskipF, hst, WellFormed]
        exact ⟨hEp, hAccR, hAccLeIssR, hAccLeCons, hConsLeIss, hBusy, hIdle, hStop hst⟩

theorem runTrace_preserves_wellFormed (s : State) (trace : List Event) (hwf : WellFormed s) :
    WellFormed (runTrace s trace) := by
  induction trace generalizing s with
  | nil => exact hwf
  | cons ev rest ih => exact ih (step s ev).1 (step_preserves_wellFormed s ev hwf)

/-- G6 Theorem 1: Only the current live, uncanceled, current-epoch matching `Complete(.ok)`
    can advance `acceptedDataJob`, and when it does it advances to `s.issuedJob`. -/
theorem only_current_live_job_advances_data (s : State) (ev : Event)
    (hadv : (step s ev).1.acceptedDataJob ≠ s.acceptedDataJob) :
    s.stopping = false ∧
    s.busy = true ∧
    s.canceled = false ∧
    s.runningEpoch = s.settingsEpoch ∧
    s.acceptedDataJob < s.issuedJob ∧
    ev = .complete s.issuedJob s.runningEpoch .ok ∧
    (step s ev).1.acceptedDataJob = s.issuedJob := by
  cases ev with
  | quit =>
    cases h : s.stopping <;> simp [step, h] at hadv
  | start =>
    cases hst : s.stopping
    · cases hb : s.busy
      · simp [step, hst, hb, tryDispatch_acceptedDataJob] at hadv
      · simp [step, hst, hb] at hadv
    · simp [step, hst] at hadv
  | due =>
    cases hst : s.stopping
    · cases hb : s.busy
      · simp [step, hst, hb, tryDispatch_acceptedDataJob] at hadv
      · simp [step, hst, hb] at hadv
    · simp [step, hst] at hadv
  | refresh =>
    cases hst : s.stopping
    · cases hb : s.busy
      · simp [step, hst, hb, tryDispatch_acceptedDataJob] at hadv
      · simp [step, hst, hb] at hadv
    · simp [step, hst] at hadv
  | editQuery =>
    cases hst : s.stopping
    · simp only [step, hst, Bool.false_eq_true, ite_false, checkedSucc] at hadv
      by_cases hlt : s.settingsEpoch < s.maxId
      · simp only [hlt, ite_true] at hadv
        cases hb : s.busy
        · simp [hb, tryDispatch_acceptedDataJob] at hadv
        · simp [hb] at hadv
      · simp [hlt] at hadv
    · simp [step, hst] at hadv
  | editDisplay =>
    cases hst : s.stopping <;> simp [step, hst] at hadv
  | cancel =>
    cases hst : s.stopping
    · cases hb : s.busy <;> simp [step, hst, hb] at hadv
    · simp [step, hst] at hadv
  | offer =>
    cases hst : s.stopping
    · by_cases hoff0 : s.outstandingOffer = 0
      · simp only [step, hst, hoff0, bne_self_eq_false, Bool.or_false, Bool.false_eq_true, ite_false, checkedSucc] at hadv
        by_cases hlt : s.issuedRevision < s.maxId <;> simp [hlt] at hadv
      · have hne : (s.outstandingOffer != 0) = true := bne_iff_ne.mpr hoff0
        simp [step, hst, hne] at hadv
    · simp [step, hst] at hadv
  | ack rev =>
    by_cases h0 : s.outstandingOffer = 0
    · simp [step, h0] at hadv
    · have h0b : (s.outstandingOffer == 0) = false := beq_false_of_ne h0
      by_cases h1 : rev = s.outstandingOffer
      · subst h1; simp [step, h0b] at hadv
      · have h1b : (rev == s.outstandingOffer) = false := beq_false_of_ne h1
        by_cases h2 : rev = s.acceptedRevision
        · subst h2; simp [step, h0b, h1b] at hadv
        · have h2b : (rev == s.acceptedRevision) = false := beq_false_of_ne h2
          simp [step, h0b, h1b, h2b] at hadv
  | reject rev =>
    by_cases h0 : (s.outstandingOffer == 0 || rev != s.outstandingOffer) = true
    · simp [step, h0] at hadv
    · have h0F : (s.outstandingOffer == 0 || rev != s.outstandingOffer) = false := Bool.eq_false_iff.mpr h0
      cases hst : s.stopping
      · cases hret : s.errorRetryUsed <;> simp [step, h0F, hst, hret] at hadv
      · simp [step, h0F, hst] at hadv
  | complete id epoch outcome =>
    by_cases hmatch : (s.busy && (id == s.issuedJob) && (epoch == s.runningEpoch) && decide (s.lastConsumedJob < id)) = true
    · have hmatch' := hmatch
      simp only [Bool.and_eq_true, beq_iff_eq, decide_eq_true_eq] at hmatch'
      rcases hmatch' with ⟨⟨⟨hb, hid⟩, hepoch⟩, _⟩
      subst hid; subst hepoch
      cases hst : s.stopping
      · simp only [step, hmatch, hst, Bool.false_eq_true, ite_true, ite_false] at hadv
        by_cases hlive : ((!s.canceled && (s.runningEpoch == s.settingsEpoch)) && (outcome == .ok) && decide (s.acceptedDataJob < s.issuedJob)) = true
        · have hlive' := hlive
          simp only [Bool.and_eq_true, Bool.not_eq_true', beq_iff_eq, decide_eq_true_eq] at hlive'
          rcases hlive' with ⟨⟨⟨hnc, heq⟩, hok⟩, haccLt⟩
          subst hok
          refine ⟨rfl, hb, hnc, heq, haccLt, rfl, ?_⟩
          simp only [step, hmatch, hst, hlive, Bool.false_eq_true, ite_true, ite_false]
          cases hp : s.pending
          · simp
          · simp [tryDispatch_acceptedDataJob]
        · have hliveF : ((!s.canceled && (s.runningEpoch == s.settingsEpoch)) && (outcome == .ok) && decide (s.acceptedDataJob < s.issuedJob)) = false := Bool.eq_false_iff.mpr hlive
          simp only [hliveF, Bool.false_eq_true, ite_false] at hadv
          by_cases herr : ((!s.canceled && (s.runningEpoch == s.settingsEpoch)) && (outcome == .err)) = true
          · simp only [herr, ite_true] at hadv
            cases hp : s.pending <;> simp [hp, tryDispatch_acceptedDataJob] at hadv
          · have herrF : ((!s.canceled && (s.runningEpoch == s.settingsEpoch)) && (outcome == .err)) = false := Bool.eq_false_iff.mpr herr
            simp only [herrF, Bool.false_eq_true, ite_false] at hadv
            cases hp : s.pending <;> simp [hp, tryDispatch_acceptedDataJob] at hadv
      · simp only [step, hmatch, hst, ite_true] at hadv
        exact absurd rfl hadv
    · simp [step, hmatch] at hadv

/-- Stale-epoch errors never overwrite status or accepted data. -/
theorem stale_epoch_error_cannot_overwrite_status (s : State) (id epoch : Nat)
    (hstale : epoch ≠ s.settingsEpoch) :
    (step s (.complete id epoch .err)).1.status = s.status ∧
    (step s (.complete id epoch .err)).1.acceptedDataJob = s.acceptedDataJob := by
  by_cases hmatch : (s.busy && (id == s.issuedJob) && (epoch == s.runningEpoch) && decide (s.lastConsumedJob < id)) = true
  · have hbeq : (epoch == s.settingsEpoch) = false := beq_false_of_ne hstale
    cases hst : s.stopping
    · simp only [step, hmatch, hst, hbeq, Bool.and_false, Bool.false_and, Bool.false_eq_true, ite_true, ite_false]
      cases hp : s.pending
      · simp
      · simp [tryDispatch_status, tryDispatch_acceptedDataJob]
    · simp [step, hmatch, hst]
  · simp [step, hmatch]

/-- A canceled job cannot advance accepted data even if the worker reports `Outcome.ok`. -/
theorem canceled_job_cannot_advance_data (s : State) (id epoch : Nat) (outcome : Outcome)
    (hcan : s.canceled = true) :
    (step s (.complete id epoch outcome)).1.acceptedDataJob = s.acceptedDataJob := by
  by_cases h : (step s (.complete id epoch outcome)).1.acceptedDataJob = s.acceptedDataJob
  · exact h
  · have ⟨_, _, hnc, _, _, _, _⟩ := only_current_live_job_advances_data s (.complete id epoch outcome) h
    rw [hcan] at hnc
    cases hnc

/-- Mismatched or already-consumed completions are strictly inert. -/
theorem mismatched_or_consumed_completion_inert (s : State) (id epoch : Nat) (outcome : Outcome)
    (hbad : s.busy = false ∨ id ≠ s.issuedJob ∨ epoch ≠ s.runningEpoch ∨ id ≤ s.lastConsumedJob) :
    step s (.complete id epoch outcome) = (s, Effects.none) := by
  have hf : (s.busy && (id == s.issuedJob) && (epoch == s.runningEpoch) && decide (s.lastConsumedJob < id)) = false := by
    rcases hbad with hb | hid | hepoch | hle
    · simp [hb]
    · have : (id == s.issuedJob) = false := beq_false_of_ne hid
      simp [this]
    · have : (epoch == s.runningEpoch) = false := beq_false_of_ne hepoch
      simp [this]
    · have : decide (s.lastConsumedJob < id) = false := by
        simp only [decide_eq_false_iff_not]; omega
      simp [this]
  simp [step, hf]

/-- G6 Theorem 2: Duplicate consumption of any job is strictly inert. Even if a follow-up
    job was immediately dispatched on the first completion, redelivering the consumed `id`
    (with any epoch or outcome) does nothing. -/
theorem duplicate_consumption_inert (s : State) (id epoch epoch2 : Nat)
    (out1 out2 : Outcome)
    (hmatch : s.busy = true ∧ id = s.issuedJob ∧ epoch = s.runningEpoch ∧ s.lastConsumedJob < id) :
    let s1 := (step s (.complete id epoch out1)).1
    step s1 (.complete id epoch2 out2) = (s1, Effects.none) := by
  intro s1
  have hcons : id ≤ s1.lastConsumedJob := by
    rcases hmatch with ⟨hb, hid, hepoch, hlt⟩
    subst hid; subst hepoch
    have hm : (s.busy && (s.issuedJob == s.issuedJob) && (s.runningEpoch == s.runningEpoch) &&
               decide (s.lastConsumedJob < s.issuedJob)) = true := by
      simp [hb, hlt]
    change s.issuedJob ≤ (step s (.complete s.issuedJob s.runningEpoch out1)).1.lastConsumedJob
    cases hst : s.stopping
    · simp only [step, hm, hst, Bool.false_eq_true, ite_true, ite_false]
      by_cases h1 : ((!s.canceled && (s.runningEpoch == s.settingsEpoch)) && (out1 == .ok) && decide (s.acceptedDataJob < s.issuedJob)) = true
      · simp only [h1, ite_true]
        cases hp : s.pending <;> simp [tryDispatch_lastConsumedJob]
      · have h1F : ((!s.canceled && (s.runningEpoch == s.settingsEpoch)) && (out1 == .ok) && decide (s.acceptedDataJob < s.issuedJob)) = false := Bool.eq_false_iff.mpr h1
        simp only [h1F, Bool.false_eq_true, ite_false]
        by_cases h2 : ((!s.canceled && (s.runningEpoch == s.settingsEpoch)) && (out1 == .err)) = true
        · simp only [h2, ite_true]
          cases hp : s.pending <;> simp [tryDispatch_lastConsumedJob]
        · have h2F : ((!s.canceled && (s.runningEpoch == s.settingsEpoch)) && (out1 == .err)) = false := Bool.eq_false_iff.mpr h2
          simp only [h2F, Bool.false_eq_true, ite_false]
          cases hp : s.pending <;> simp [tryDispatch_lastConsumedJob]
    · simp only [step, hm, hst, ite_true]
      exact Nat.le_refl _
  exact mismatched_or_consumed_completion_inert s1 id epoch2 out2 (Or.inr (Or.inr (Or.inr hcons)))

/-- G6 Theorem 3: `Quit` is absorbing for stopping, dispatch, publication, offers, and data advancement. -/
theorem quit_absorbing_step (s : State) (ev : Event) (hstop : s.stopping = true) :
    let (s', eff) := step s ev
    s'.stopping = true ∧
    eff.dispatch = false ∧
    eff.publish = .none ∧
    eff.offerRev = 0 ∧
    s'.acceptedDataJob = s.acceptedDataJob := by
  cases ev with
  | quit => simp [step, hstop, Effects.none]
  | start => simp [step, hstop, Effects.none]
  | due => simp [step, hstop, Effects.none]
  | refresh => simp [step, hstop, Effects.none]
  | editQuery => simp [step, hstop, Effects.none]
  | editDisplay => simp [step, hstop, Effects.none]
  | cancel => simp [step, hstop, Effects.none]
  | offer => simp [step, hstop, Effects.none]
  | complete id epoch outcome =>
    by_cases hm : (s.busy && (id == s.issuedJob) && (epoch == s.runningEpoch) && decide (s.lastConsumedJob < id)) = true
    · simp [step, hm, hstop]
    · simp [step, hm, hstop, Effects.none]
  | ack rev =>
    by_cases h0 : s.outstandingOffer = 0
    · simp [step, h0, hstop, Effects.none]
    · have h0b : (s.outstandingOffer == 0) = false := beq_false_of_ne h0
      by_cases h1 : rev = s.outstandingOffer
      · subst h1; simp [step, h0b, hstop, Effects.none]
      · have h1b : (rev == s.outstandingOffer) = false := beq_false_of_ne h1
        by_cases h2 : rev = s.acceptedRevision
        · subst h2; simp [step, h0b, h1b, hstop, Effects.none]
        · have h2b : (rev == s.acceptedRevision) = false := beq_false_of_ne h2
          simp [step, h0b, h1b, h2b]
  | reject rev =>
    by_cases h0 : (s.outstandingOffer == 0 || rev != s.outstandingOffer) = true
    · simp [step, h0, hstop, Effects.none]
    · have h0F : (s.outstandingOffer == 0 || rev != s.outstandingOffer) = false := Bool.eq_false_iff.mpr h0
      simp [step, h0F, hstop, Effects.none]

/-- Multi-step trace absorption: once `stopping = true`, no trace of arbitrary events
    can clear `stopping` or advance `acceptedDataJob`. -/
theorem quit_absorbing_trace (s : State) (trace : List Event) (hstop : s.stopping = true) :
    (runTrace s trace).stopping = true ∧
    (runTrace s trace).acceptedDataJob = s.acceptedDataJob := by
  induction trace generalizing s with
  | nil => exact ⟨hstop, rfl⟩
  | cons ev rest ih =>
    have h1 := quit_absorbing_step s ev hstop
    have h2 := ih (step s ev).1 h1.1
    exact ⟨h2.1, h2.2.trans h1.2.2.2.2⟩

/-- `Quit` immediately revokes admission, clears pending work, and emits stop without dispatching. -/
theorem quit_immediately_stops (s : State) :
    let (s', eff) := step s .quit
    s'.stopping = true ∧
    (s.stopping = false → s'.pending = false ∧ eff.stop = true ∧ eff.signalStop = s.busy) ∧
    eff.dispatch = false ∧
    eff.publish = .none := by
  cases hst : s.stopping
  · simp [step, hst]
  · simp [step, hst, Effects.none]

/-- Presentation-only `EditDisplay` never advances `acceptedDataJob` or touches job slots. -/
theorem display_edit_never_advances_data (s : State) :
    let (s', eff) := step s .editDisplay
    s' = s ∧ eff.dispatch = false := by
  cases hst : s.stopping <;> simp [step, hst, Effects.none]

/-- G6 Theorem 4: One pending bit suffices. Any burst of `n + 1` `Refresh` events while busy
    produces the exact same state as a single `Refresh` with zero extra dispatches. -/
def repeatRefresh : Nat → State → State
  | 0, s => s
  | n + 1, s => repeatRefresh n (step s .refresh).1

theorem refresh_while_busy_idempotent (s : State) (hnotStop : s.stopping = false) (hbusy : s.busy = true) :
    step s .refresh = ({ s with pending := true }, Effects.none) := by
  cases s
  simp only at hnotStop hbusy
  subst hnotStop; subst hbusy
  rfl

theorem single_pending_bit_coalesces (n : Nat) (s : State)
    (hnotStop : s.stopping = false) (hbusy : s.busy = true) :
    repeatRefresh (n + 1) s = { s with pending := true } := by
  cases s
  simp only at hnotStop hbusy
  subst hnotStop; subst hbusy
  induction n with
  | zero => rfl
  | succ k ih =>
    change repeatRefresh (k + 1) _ = _
    simpa [repeatRefresh, step] using ih

/-- `Cancel` while busy clears preexisting pending work and invalidates the running job;
    a subsequent `Refresh` sets `pending = true` while keeping `canceled = true`. -/
theorem cancel_clears_pending_and_refresh_requeues (s : State)
    (hnotStop : s.stopping = false) (hbusy : s.busy = true) :
    let (s1, eff1) := step s .cancel
    let (s2, eff2) := step s1 .refresh
    s1.pending = false ∧ s1.canceled = true ∧ eff1.signalStop = true ∧
    s2.pending = true ∧ s2.canceled = true ∧ eff2.dispatch = false := by
  cases s
  simp only at hnotStop hbusy
  subst hnotStop; subst hbusy
  simp [step, Effects.none]

/-- Single-flight offers never overlap and strictly increase revisions over `acceptedRevision`. -/
theorem offer_single_flight_and_strictly_increasing (s : State) (hwf : WellFormed s) :
    let (s', eff) := step s .offer
    (s.outstandingOffer ≠ 0 → s' = s ∧ eff.offerRev = 0) ∧
    (eff.offerRev ≠ 0 → s.acceptedRevision < eff.offerRev ∧ s.issuedRevision < eff.offerRev ∧ s'.outstandingOffer = eff.offerRev) := by
  rcases hwf with ⟨_, _, hAccLeIssR, _, _, _, _, _, _⟩
  dsimp only
  constructor
  · intro hne
    have hb : (s.stopping || (s.outstandingOffer != 0)) = true := by
      have : (s.outstandingOffer != 0) = true := bne_iff_ne.mpr hne
      simp [this]
    simp [step, hb, Effects.none]
  · intro hoff
    cases hst : s.stopping
    · by_cases hoff0 : s.outstandingOffer = 0
      · simp only [step, hst, hoff0, bne_self_eq_false, Bool.or_false, Bool.false_eq_true, ite_false, checkedSucc] at hoff ⊢
        by_cases hlt : s.issuedRevision < s.maxId
        · simp only [hlt, ite_true]
          exact ⟨by omega, by omega, trivial⟩
        · simp [hlt] at hoff
      · have hne : (s.outstandingOffer != 0) = true := bne_iff_ne.mpr hoff0
        simp [step, hst, hne, Effects.none] at hoff
    · simp [step, hst, Effects.none] at hoff

/-- Second consecutive offer rejection halts admission cleanly. -/
theorem second_reject_stops_admission (s : State)
    (hnotStop : s.stopping = false)
    (hout : s.outstandingOffer ≠ 0)
    (hused : s.errorRetryUsed = true) :
    let (s', eff) := step s (.reject s.outstandingOffer)
    s'.outstandingOffer = 0 ∧ s'.stopping = true ∧ eff.stop = true := by
  have h0 : (s.outstandingOffer == 0) = false := beq_false_of_ne hout
  simp [step, h0, hnotStop, hused]

/-! ### 2. Checked `(UTC Day, Agent)` Cell Folding & Conservation (G6) -/

inductive Agent where
  | claude
  | codex
  | agy
  deriving DecidableEq, Repr

structure LaneTotals where
  input     : Nat
  output    : Nat
  creation  : Nat
  read      : Nat
  cost      : Nat  -- nonnegative USD in integer picodollars (10^-12 USD)
  estimated : Bool
  deriving DecidableEq, Repr

def LaneTotals.zero : LaneTotals :=
  { input := 0, output := 0, creation := 0, read := 0, cost := 0, estimated := false }

def LaneTotals.add (a b : LaneTotals) : LaneTotals :=
  { input     := a.input + b.input
    output    := a.output + b.output
    creation  := a.creation + b.creation
    read      := a.read + b.read
    cost      := a.cost + b.cost
    estimated := a.estimated || b.estimated }

def LaneTotals.totalTokens (t : LaneTotals) : Nat :=
  t.input + t.output + t.creation + t.read

def LaneTotals.le (a b : LaneTotals) : Prop :=
  a.input ≤ b.input ∧
  a.output ≤ b.output ∧
  a.creation ≤ b.creation ∧
  a.read ≤ b.read ∧
  a.cost ≤ b.cost

theorem LaneTotals.zero_add (a : LaneTotals) : LaneTotals.zero.add a = a := by
  cases a; simp [LaneTotals.zero, LaneTotals.add]

theorem LaneTotals.add_zero (a : LaneTotals) : a.add LaneTotals.zero = a := by
  cases a; simp [LaneTotals.zero, LaneTotals.add]

theorem LaneTotals.add_comm (a b : LaneTotals) : a.add b = b.add a := by
  cases a; cases b
  simp only [LaneTotals.add]
  congr 1 <;> first | omega | exact Bool.or_comm _ _

theorem LaneTotals.add_assoc (a b c : LaneTotals) : (a.add b).add c = a.add (b.add c) := by
  cases a; cases b; cases c
  simp only [LaneTotals.add]
  congr 1 <;> first | omega | exact Bool.or_assoc _ _ _

theorem LaneTotals.totalTokens_add (a b : LaneTotals) :
    (a.add b).totalTokens = a.totalTokens + b.totalTokens := by
  simp [LaneTotals.add, LaneTotals.totalTokens]; omega

theorem LaneTotals.le_trans {a b c : LaneTotals} (h1 : a.le b) (h2 : b.le c) : a.le c := by
  rcases h1 with ⟨i1, o1, c1, r1, k1⟩
  rcases h2 with ⟨i2, o2, c2, r2, k2⟩
  exact ⟨Nat.le_trans i1 i2, Nat.le_trans o1 o2, Nat.le_trans c1 c2,
         Nat.le_trans r1 r2, Nat.le_trans k1 k2⟩

theorem LaneTotals.le_add_left (a b : LaneTotals) : a.le (a.add b) := by
  simp [LaneTotals.le, LaneTotals.add]

theorem LaneTotals.le_add_right (a b : LaneTotals) : b.le (a.add b) := by
  simp [LaneTotals.le, LaneTotals.add]

structure DailyRow where
  day    : Nat
  agent  : Agent
  totals : LaneTotals
  deriving DecidableEq, Repr

abbrev CellKey := Nat × Agent

def sumLanes : List LaneTotals → LaneTotals
  | [] => LaneTotals.zero
  | x :: xs => x.add (sumLanes xs)

def insertCell (k : CellKey) (t : LaneTotals) : List (CellKey × LaneTotals) → List (CellKey × LaneTotals)
  | [] => [(k, t)]
  | (k', t') :: rest =>
    if k = k' then
      (k', t'.add t) :: rest
    else
      (k', t') :: insertCell k t rest

def foldCells : List DailyRow → List (CellKey × LaneTotals)
  | [] => []
  | r :: rest => insertCell (r.day, r.agent) r.totals (foldCells rest)

def sumCells (cs : List (CellKey × LaneTotals)) : LaneTotals :=
  sumLanes (cs.map Prod.snd)

theorem mem_keys_insertCell (k : CellKey) (t : LaneTotals)
    (cs : List (CellKey × LaneTotals)) (q : CellKey) :
    q ∈ (insertCell k t cs).map Prod.fst ↔ q = k ∨ q ∈ cs.map Prod.fst := by
  induction cs with
  | nil => simp [insertCell]
  | cons c rest ih =>
    rcases c with ⟨k', t'⟩
    unfold insertCell
    by_cases h : k = k'
    · subst h
      simp only [ite_true, List.map_cons, List.mem_cons]
      constructor
      · intro h1; exact Or.inr h1
      · intro h1; rcases h1 with rfl | h2; exact Or.inl rfl; exact h2
    · simp only [h, ite_false, List.map_cons, List.mem_cons, ih]
      constructor
      · intro h1
        rcases h1 with rfl | rfl | h2
        · exact Or.inr (Or.inl rfl)
        · exact Or.inl rfl
        · exact Or.inr (Or.inr h2)
      · intro h1
        rcases h1 with rfl | rfl | h2
        · exact Or.inr (Or.inl rfl)
        · exact Or.inl rfl
        · exact Or.inr (Or.inr h2)

theorem nodup_keys_insertCell (k : CellKey) (t : LaneTotals)
    (cs : List (CellKey × LaneTotals)) (hnd : (cs.map Prod.fst).Nodup) :
    ((insertCell k t cs).map Prod.fst).Nodup := by
  induction cs with
  | nil => simp [insertCell]
  | cons c rest ih =>
    rcases c with ⟨k', t'⟩
    simp only [List.map_cons, List.nodup_cons] at hnd
    unfold insertCell
    by_cases h : k = k'
    · subst h; simp only [ite_true, List.map_cons, List.nodup_cons]; exact hnd
    · simp only [h, ite_false, List.map_cons, List.nodup_cons]
      refine ⟨?_, ih hnd.2⟩
      intro hmem
      rw [mem_keys_insertCell] at hmem
      rcases hmem with rfl | hrest
      · exact h rfl
      · exact hnd.1 hrest

/-- Every folded `(UTC day, agent)` cell table has strictly unique keys. -/
theorem foldCells_keys_nodup (rows : List DailyRow) :
    ((foldCells rows).map Prod.fst).Nodup := by
  induction rows with
  | nil => simp [foldCells]
  | cons r rest ih => exact nodup_keys_insertCell (r.day, r.agent) r.totals (foldCells rest) ih

theorem sumCells_insertCell (k : CellKey) (t : LaneTotals)
    (cs : List (CellKey × LaneTotals)) :
    sumCells (insertCell k t cs) = (sumCells cs).add t := by
  induction cs with
  | nil => simp [insertCell, sumCells, sumLanes, LaneTotals.zero_add, LaneTotals.add_zero]
  | cons c rest ih =>
    rcases c with ⟨k', t'⟩
    unfold insertCell
    by_cases h : k = k'
    · subst h
      simp only [ite_true, sumCells, List.map_cons, sumLanes]
      rw [LaneTotals.add_assoc, LaneTotals.add_comm t (sumLanes (rest.map Prod.snd)), ← LaneTotals.add_assoc]
    · simp only [h, ite_false, sumCells, List.map_cons, sumLanes]
      simp only [sumCells] at ih
      rw [ih, LaneTotals.add_assoc]

/-- G6 Theorem 5: Folding daily rows into `(UTC day, agent)` cells conserves all four
    token lanes, cost, and estimated flag identically. -/
theorem foldCells_conserves_totals (rows : List DailyRow) :
    sumCells (foldCells rows) = sumLanes (rows.map DailyRow.totals) := by
  induction rows with
  | nil => simp [foldCells, sumCells, sumLanes]
  | cons r rest ih =>
    simp only [foldCells, List.map_cons, sumLanes]
    rw [sumCells_insertCell, ih, LaneTotals.add_comm]

theorem foldCells_conserves_totalTokens (rows : List DailyRow) :
    (sumCells (foldCells rows)).totalTokens = (sumLanes (rows.map DailyRow.totals)).totalTokens :=
  congrArg LaneTotals.totalTokens (foldCells_conserves_totals rows)

/-- Filtering folded cells by a specific UTC day (e.g., `today` in daily mode) conserves
    the exact sum of all raw rows on that day. -/
private theorem sumCells_filter_day_insertCell (targetDay : Nat) (k : CellKey) (t : LaneTotals)
    (cs : List (CellKey × LaneTotals)) :
    sumCells ((insertCell k t cs).filter (fun p => p.1.1 == targetDay)) =
      if k.1 == targetDay then
        (sumCells (cs.filter (fun p => p.1.1 == targetDay))).add t
      else
        sumCells (cs.filter (fun p => p.1.1 == targetDay)) := by
  induction cs with
  | nil =>
    unfold insertCell
    by_cases h : (k.1 == targetDay) = true
    · simp [h, sumCells, sumLanes, LaneTotals.zero_add, LaneTotals.add_zero]
    · have hf : (k.1 == targetDay) = false := Bool.eq_false_iff.mpr h
      simp [hf, sumCells, sumLanes]
  | cons c rest ih =>
    rcases c with ⟨k', t'⟩
    unfold insertCell
    by_cases heq : k = k'
    · subst heq
      simp only [ite_true, List.filter_cons]
      by_cases hd : (k.1 == targetDay) = true
      · simp only [hd, ite_true, sumCells, List.map_cons, sumLanes]
        rw [LaneTotals.add_assoc, LaneTotals.add_comm t _, ← LaneTotals.add_assoc]
      · have hf : (k.1 == targetDay) = false := Bool.eq_false_iff.mpr hd
        simp [hf]
    · simp only [heq, ite_false, List.filter_cons]
      by_cases hd' : (k'.1 == targetDay) = true
      · simp only [hd', ite_true]
        by_cases hd : (k.1 == targetDay) = true
        · simp only [hd, ite_true, sumCells, List.map_cons, sumLanes] at ih ⊢
          rw [ih, LaneTotals.add_assoc]
        · have hf : (k.1 == targetDay) = false := Bool.eq_false_iff.mpr hd
          simp only [hf, Bool.false_eq_true, ite_false, sumCells, List.map_cons, sumLanes] at ih ⊢
          rw [ih]
      · have hf' : (k'.1 == targetDay) = false := Bool.eq_false_iff.mpr hd'
        simp only [hf', Bool.false_eq_true, ite_false]
        exact ih

theorem foldCells_today_conserves_active (rows : List DailyRow) (today : Nat) :
    sumCells ((foldCells rows).filter (fun p => p.1.1 == today)) =
    sumLanes ((rows.filter (fun r => r.day == today)).map DailyRow.totals) := by
  induction rows with
  | nil => simp [foldCells, sumCells, sumLanes]
  | cons r rest ih =>
    simp only [foldCells, List.filter_cons]
    rw [sumCells_filter_day_insertCell]
    by_cases hd : (r.day == today) = true
    · simp only [hd, ite_true, List.map_cons, sumLanes, ih]
      exact LaneTotals.add_comm _ _
    · have hf : (r.day == today) = false := Bool.eq_false_iff.mpr hd
      simp only [hf, Bool.false_eq_true, ite_false, ih]

/-- Finite universe of all `30 × 3 = 90` valid `(UTC day, agent)` cell keys. -/
def allAgents : List Agent := [.claude, .codex, .agy]

def allValidKeys : List CellKey :=
  (List.range 30).flatMap (fun d => allAgents.map (fun a => (d, a)))

theorem allValidKeys_length : allValidKeys.length = 90 := by
  decide

theorem mem_allValidKeys (k : CellKey) (h : k.1 < 30) : k ∈ allValidKeys := by
  rcases k with ⟨d, a⟩
  simp only [allValidKeys, List.mem_flatMap, List.mem_range, List.mem_map]
  refine ⟨d, h, a, ?_, rfl⟩
  cases a <;> simp [allAgents]

private theorem foldCells_keys_subset (rows : List DailyRow)
    (hdays : ∀ r ∈ rows, r.day < 30) :
    ∀ k ∈ (foldCells rows).map Prod.fst, k ∈ allValidKeys := by
  induction rows with
  | nil => intro k hk; cases hk
  | cons r rest ih =>
    intro k hk
    simp only [foldCells] at hk
    rw [mem_keys_insertCell] at hk
    rcases hk with rfl | hrest
    · exact mem_allValidKeys (r.day, r.agent) (hdays r List.mem_cons_self)
    · exact ih (fun x hx => hdays x (List.mem_cons_of_mem r hx)) k hrest

/-- Elementary pigeonhole bound: a duplicate-free list whose elements all lie in `U`
    has length `≤ U.length`. -/
private theorem nodup_length_le_of_subset [DecidableEq α] :
    ∀ (xs ys : List α), xs.Nodup → (∀ x ∈ xs, x ∈ ys) → xs.length ≤ ys.length
  | [], _, _, _ => Nat.zero_le _
  | x :: xs, ys, hnd, hsub => by
    simp only [List.nodup_cons] at hnd
    have hx : x ∈ ys := hsub x List.mem_cons_self
    have hsub' : ∀ z ∈ xs, z ∈ ys.erase x := by
      intro z hz
      have hne : z ≠ x := fun h => hnd.1 (h ▸ hz)
      exact (List.mem_erase_of_ne hne).mpr (hsub z (List.mem_cons_of_mem x hz))
    have ih := nodup_length_le_of_subset xs (ys.erase x) hnd.2 hsub'
    have herase : (ys.erase x).length + 1 = ys.length := by
      have hlen := List.length_erase_of_mem hx
      have hpos : 0 < ys.length := List.length_pos_of_mem hx
      omega
    simp only [List.length_cons]
    omega

/-- Cardinality bound: folding arbitrarily many daily rows over the 30-day window
    produces at most `90` `SessionRecord` cells, well within `IDENTITY_GROUP_LIMIT` (1024). -/
theorem foldCells_card_le_90 (rows : List DailyRow) (hdays : ∀ r ∈ rows, r.day < 30) :
    (foldCells rows).length ≤ 90 ∧ (foldCells rows).length ≤ 1024 := by
  have hnd := foldCells_keys_nodup rows
  have hsub := foldCells_keys_subset rows hdays
  have hlen : ((foldCells rows).map Prod.fst).length ≤ allValidKeys.length :=
    nodup_length_le_of_subset ((foldCells rows).map Prod.fst) allValidKeys hnd hsub
  rw [List.length_map, allValidKeys_length] at hlen
  exact ⟨hlen, Nat.le_trans hlen (by decide)⟩

private theorem mem_le_sumLanes (t : LaneTotals) (ts : List LaneTotals) (h : t ∈ ts) :
    t.le (sumLanes ts) := by
  induction ts with
  | nil => cases h
  | cons x rest ih =>
    simp only [List.mem_cons] at h
    rcases h with rfl | hrest
    · exact LaneTotals.le_add_left t (sumLanes rest)
    · exact LaneTotals.le_trans (ih hrest) (LaneTotals.le_add_right x (sumLanes rest))

/-- Fixed-width safety: if grand totals fit in `u64` tokens and 96-bit picodollar cost,
    every folded `(UTC day, agent)` cell fits without overflow. -/
theorem foldCells_cell_fits_fixed_width (rows : List DailyRow) (k : CellKey) (t : LaneTotals)
    (hmem : (k, t) ∈ foldCells rows)
    (hTok : (sumLanes (rows.map DailyRow.totals)).totalTokens < 2^64)
    (hCost : (sumLanes (rows.map DailyRow.totals)).cost < 2^96) :
    t.input < 2^64 ∧ t.output < 2^64 ∧ t.creation < 2^64 ∧ t.read < 2^64 ∧
    t.totalTokens < 2^64 ∧ t.cost < 2^96 := by
  have hle : t.le (sumLanes (rows.map DailyRow.totals)) := by
    rw [← foldCells_conserves_totals rows]
    exact mem_le_sumLanes t ((foldCells rows).map Prod.snd) (List.mem_map.mpr ⟨(k, t), hmem, rfl⟩)
  rcases hle with ⟨hi, ho, hc, hr, hk⟩
  simp only [LaneTotals.totalTokens] at hTok ⊢
  omega

/-! ### 3. Settings Validation, Mask Normalization & Atomic Patch -/

def BUDGET_BIT : Nat := 1
def LEGACY_MASK : Nat := (1 <<< 3) ||| (1 <<< 6)
def ELIGIBLE_MASK : Nat := 0x3FFF &&& (0x3FFF ^^^ LEGACY_MASK)

def normalizePieMask (mask : Nat) : Nat :=
  let cleaned := mask &&& ELIGIBLE_MASK
  if cleaned == 0 then BUDGET_BIT else cleaned

def normalizeRatioMask (mask : Nat) : Nat :=
  mask &&& ELIGIBLE_MASK

theorem normalizePieMask_nonempty_and_clean (mask : Nat) :
    normalizePieMask mask ≠ 0 ∧ (normalizePieMask mask &&& LEGACY_MASK) = 0 := by
  unfold normalizePieMask
  by_cases h : (mask &&& ELIGIBLE_MASK == 0) = true
  · simp [h, BUDGET_BIT, LEGACY_MASK]
  · have hf : (mask &&& ELIGIBLE_MASK == 0) = false := Bool.eq_false_iff.mpr h
    simp only [hf, Bool.false_eq_true, ite_false]
    have hne : mask &&& ELIGIBLE_MASK ≠ 0 := fun hz => h (by simp [hz])
    refine ⟨hne, ?_⟩
    have hbit : (ELIGIBLE_MASK &&& LEGACY_MASK) = 0 := by decide
    rw [Nat.and_assoc, hbit, Nat.and_zero]

theorem normalizeRatioMask_preserves_empty_and_clean (mask : Nat) :
    normalizeRatioMask 0 = 0 ∧ (normalizeRatioMask mask &&& LEGACY_MASK) = 0 := by
  constructor
  · decide
  · unfold normalizeRatioMask
    have hbit : (ELIGIBLE_MASK &&& LEGACY_MASK) = 0 := by decide
    rw [Nat.and_assoc, hbit, Nat.and_zero]

/-- Checked USD budget in cents (`0.01..=999999.99`). -/
def validBudgetCents (cents : Nat) : Bool :=
  decide (1 ≤ cents ∧ cents ≤ 99999999)

/-- Every valid USD budget fits cleanly in 96-bit picodollars (`cents * 10^10 < 2^96`). -/
theorem validBudgetCents_fits_pico96 (cents : Nat) (h : validBudgetCents cents = true) :
    1 ≤ cents ∧ cents * 10000000000 < 2^96 := by
  unfold validBudgetCents at h
  simp only [decide_eq_true_eq] at h
  omega

def validRefreshSecs (secs : Nat) : Bool :=
  decide (1 ≤ secs ∧ secs ≤ 3600)

def validSourcesMask (configured enabled : Nat) : Bool :=
  decide (enabled ≠ 0 ∧ (enabled &&& configured) = enabled)

inductive CycleKind where
  | daily
  | weekly
  deriving DecidableEq, Repr

structure SessionSettings where
  budgetCents : Option Nat
  cycle       : CycleKind
  refreshSecs : Nat
  sourcesMask : Nat
  deriving DecidableEq, Repr

structure SettingsPatch where
  budgetCents : Option (Option Nat) := none
  cycle       : Option CycleKind := none
  refreshSecs : Option Nat := none
  sourcesMask : Option Nat := none
  deriving DecidableEq, Repr

def settingsValid (configured : Nat) (s : SessionSettings) : Bool :=
  (match s.budgetCents with | none => true | some c => validBudgetCents c) &&
  validRefreshSecs s.refreshSecs &&
  validSourcesMask configured s.sourcesMask

/-- Atomic all-or-none settings patch: commits all edited fields iff valid, otherwise
    retains prior settings unchanged. -/
def applySettingsPatch (configured : Nat) (cur : SessionSettings) (p : SettingsPatch) :
    SessionSettings × Bool :=
  let cand : SessionSettings := {
    budgetCents := p.budgetCents.getD cur.budgetCents
    cycle       := p.cycle.getD cur.cycle
    refreshSecs := p.refreshSecs.getD cur.refreshSecs
    sourcesMask := p.sourcesMask.getD cur.sourcesMask
  }
  if settingsValid configured cand then (cand, true) else (cur, false)

theorem applySettingsPatch_all_or_none (configured : Nat) (cur : SessionSettings)
    (p : SettingsPatch) :
    let (res, ok) := applySettingsPatch configured cur p
    (ok = true → settingsValid configured res = true) ∧
    (ok = false → res = cur) := by
  unfold applySettingsPatch
  dsimp only
  cases hv : settingsValid configured _ with
  | true => simp [hv]
  | false => simp

/-- Odin `validate_patch`: only the patch's own fields are validated (a patch never
    re-validates untouched current fields), and the enabled mask is intersected with the
    configured kinds (`enabled & configured & SRC_ALL_BITS`) which must stay non-empty. -/
def patchValid (configured : Nat) (p : SettingsPatch) : Bool :=
  (match p.budgetCents with | some (some c) => validBudgetCents c | _ => true) &&
  (match p.refreshSecs with | some r => validRefreshSecs r | none => true) &&
  (match p.sourcesMask with | some m => decide ((m &&& configured &&& 7) ≠ 0) | none => true)

/-- Odin `apply_patch`: all fields atomically, enabled intersected with configured. -/
def applyPatchOdin (configured : Nat) (cur : SessionSettings) (p : SettingsPatch) :
    SessionSettings × Bool :=
  if patchValid configured p then
    ({ budgetCents := match p.budgetCents with | none => cur.budgetCents | some b => b
       cycle       := p.cycle.getD cur.cycle
       refreshSecs := p.refreshSecs.getD cur.refreshSecs
       sourcesMask := match p.sourcesMask with
                      | none => cur.sourcesMask
                      | some m => m &&& configured &&& 7 }, true)
  else (cur, false)

theorem applyPatchOdin_invalid_inert (configured : Nat) (cur : SessionSettings)
    (p : SettingsPatch) (h : patchValid configured p = false) :
    applyPatchOdin configured cur p = (cur, false) := by
  simp [applyPatchOdin, h]

theorem applyPatchOdin_sources (configured : Nat) (cur : SessionSettings)
    (p : SettingsPatch) (m : Nat) (hm : p.sourcesMask = some m)
    (h : patchValid configured p = true) :
    (applyPatchOdin configured cur p).1.sourcesMask = m &&& configured &&& 7 ∧
    (m &&& configured &&& 7) ≠ 0 := by
  have hv := h
  simp only [patchValid, hm, Bool.and_eq_true, decide_eq_true_eq] at hv
  refine ⟨?_, hv.2⟩
  simp [applyPatchOdin, h, hm]

theorem applyPatchOdin_untouched (configured : Nat) (cur : SessionSettings)
    (p : SettingsPatch) (hc : p.cycle = none) (hr : p.refreshSecs = none)
    (h : patchValid configured p = true) :
    (applyPatchOdin configured cur p).1.cycle = cur.cycle ∧
    (applyPatchOdin configured cur p).1.refreshSecs = cur.refreshSecs := by
  simp [applyPatchOdin, h, hc, hr]

/-! ### 4. 37-Day UTC Calendar Table Coverage -/

/-- A 37-day UTC table covering `[todayOrd - 29, todayOrd + 8)` covers:
    1. the 30-day selected range `[todayOrd - 29, todayOrd + 1)`,
    2. the daily active range `[todayOrd, todayOrd + 1)`, and
    3. every UTC weekly active range `[todayOrd - wd, todayOrd - wd + 7)` for `0 ≤ wd ≤ 6`. -/
theorem calendar37_covers_selected_daily_and_weekly (todayOrd : Int) (wd : Int)
    (hwd0 : 0 ≤ wd) (hwd6 : wd ≤ 6) :
    let tableStart := todayOrd - 29
    let tableEnd   := todayOrd + 8
    let selStart   := todayOrd - 29
    let selEnd     := todayOrd + 1
    let weekStart  := todayOrd - wd
    let weekEnd    := weekStart + 7
    tableStart ≤ selStart ∧ selEnd ≤ tableEnd ∧
    tableStart ≤ todayOrd ∧ todayOrd + 1 ≤ tableEnd ∧
    tableStart ≤ weekStart ∧ weekEnd ≤ tableEnd := by
  omega

/-! ### 5. Executable G6 & G2 Differential Vectors -/

theorem g6_vector_cancel_and_requeue :
    let s0 := initState
    let (s1, e1) := step s0 .start
    let (s2, _)  := step s1 .refresh
    let (s3, e3) := step s2 .cancel
    let (s4, _)  := step s3 .refresh
    let (s5, e5) := step s4 (.complete 1 1 .ok)
    let (s6, e6) := step s5 (.complete 1 1 .ok)
    let (s7, e7) := step s6 (.complete 2 1 .ok)
    e1.dispatch = true ∧ e1.dispatchId = 1 ∧
    s3.pending = false ∧ s3.canceled = true ∧ e3.signalStop = true ∧
    s5.acceptedDataJob = 0 ∧ e5.dispatch = true ∧ e5.dispatchId = 2 ∧
    s6 = s5 ∧ e6 = Effects.none ∧
    s7.acceptedDataJob = 2 ∧ e7.publish = .ready := by
  decide

theorem g6_vector_edit_epoch_fencing :
    let s0 := initState
    let (s1, _)  := step s0 .start
    let (s2, e2) := step s1 .editQuery
    let (s3, e3) := step s2 (.complete 1 1 .err)
    let (s4, e4) := step s3 (.complete 2 2 .ok)
    s2.settingsEpoch = 2 ∧ e2.signalStop = true ∧ s2.pending = true ∧
    s3.status = .loading ∧ e3.dispatch = true ∧ e3.dispatchId = 2 ∧ e3.dispatchEpoch = 2 ∧
    s4.acceptedDataJob = 2 ∧ s4.status = .ready ∧ e4.publish = .ready := by
  decide

theorem g6_vector_offer_reject_and_recovery :
    let s0 := initState
    let (s1, e1) := step s0 .offer
    let (s2, e2) := step s1 (.reject 2)
    let (s3, e3) := step s2 .offer
    let (s4, _)  := step s3 (.ack 3)
    e1.offerRev = 2 ∧
    s2.acceptedRevision = 1 ∧ s2.outstandingOffer = 0 ∧ e2.publish = .error ∧
    e3.offerRev = 3 ∧
    s4.acceptedRevision = 3 ∧ s4.errorRetryUsed = false := by
  decide

theorem g6_vector_double_reject_stops :
    let s0 := initState
    let (s1, _)  := step s0 .offer
    let (s2, _)  := step s1 (.reject 2)
    let (s3, _)  := step s2 .offer
    let (s4, e4) := step s3 (.reject 3)
    s4.stopping = true ∧ e4.stop = true := by
  decide

theorem g2_vector_opus4_budget_arithmetic :
    let ratePico : Nat := 15000000 -- $15 / 1M input tokens
    let spend1 := 100000 * ratePico
    let spend2 := 200000 * ratePico
    let capPico : Nat := 10 * 1000000000000
    spend1 = 1500000000000 ∧
    spend2 = 3000000000000 ∧
    (100 * spend1) / capPico = 15 ∧
    (100 * spend2) / capPico = 30 := by
  decide

-- Abstract committed worker binding; the event hint does not determine selection.
structure WorkerBinding where
  selection : Option Nat
  ready : Bool
  epoch : Nat
  cutoff : Option Nat
  deriving DecidableEq

def bindWorker (s : WorkerBinding) (effective _hint limit : Nat) (initOk : Bool) : WorkerBinding :=
  if s.selection = some effective then s
  else if s.epoch >= limit || !initOk then s
  else ⟨some effective, true, s.epoch + 1, none⟩

theorem binding_failure_preserves (s : WorkerBinding) (effective hint limit : Nat)
    (h : s.selection ≠ some effective) :
    bindWorker s effective hint limit false = s := by
  simp [bindWorker, h]

theorem binding_exhaustion_preserves (s : WorkerBinding) (effective hint limit : Nat)
    (h : s.selection ≠ some effective) (exhausted : s.epoch ≥ limit) :
    bindWorker s effective hint limit true = s := by
  simp [bindWorker, h, exhausted]

theorem binding_change_advances (s : WorkerBinding) (effective hint limit : Nat)
    (h : s.selection ≠ some effective) (room : s.epoch < limit) :
    bindWorker s effective hint limit true = ⟨some effective, true, s.epoch + 1, none⟩ := by
  simp [bindWorker, h, Nat.not_le_of_gt room]

theorem binding_reuse_preserves (s : WorkerBinding) (effective hint limit : Nat)
    (h : s.selection = some effective) : bindWorker s effective hint limit true = s := by
  simp [bindWorker, h]


-- An idle query edit dispatches the post-edit mask; the event key is a hint.
structure BindingDispatch where
  mask : Nat
  hint : Nat

def dispatchEdit (editedMask eventHint : Nat) : BindingDispatch :=
  ⟨editedMask, eventHint⟩

def applyDispatch (s : WorkerBinding) (d : BindingDispatch) (limit : Nat)
    (initOk : Bool) : WorkerBinding :=
  bindWorker s d.mask d.hint limit initOk

def cutoffAllowed (s : WorkerBinding) (now : Nat) : Bool :=
  match s.cutoff with
  | none => true
  | some previous => now >= previous

theorem edit_dispatch_reuse_keeps_cutoff (s : WorkerBinding) (mask hint limit now : Nat)
    (same : s.selection = some mask) :
    applyDispatch s (dispatchEdit mask hint) limit true = s ∧
    cutoffAllowed (applyDispatch s (dispatchEdit mask hint) limit true) now = cutoffAllowed s now := by
  simp [applyDispatch, dispatchEdit, bindWorker, same]

theorem edit_dispatch_change_clears_cutoff (s : WorkerBinding) (mask hint limit : Nat)
    (different : s.selection ≠ some mask) (room : s.epoch < limit) :
    applyDispatch s (dispatchEdit mask hint) limit true = ⟨some mask, true, s.epoch + 1, none⟩ := by
  simp [applyDispatch, dispatchEdit, bindWorker, different, Nat.not_le_of_gt room]

/-! ### Ranked keyed overflow folding (`IDENTITY_GROUP_LIMIT = 1024`)

Concrete model of production `build_cells` (`worker.odin`). Rows are grouped by the
`(day, machine, agent)` key; each group reserves one slot. All non-`"other"` rows are ranked
globally by `(cost desc, total tokens desc, model asc)` and the first
`free = IDENTITY_GROUP_LIMIT - |K|` of them (those whose global `rank < free`) are kept
verbatim. Every other row of the group, including a literal `"other"`, is coalesced into one
`"other"` row. Models are abstracted to naturals ordered like the strings; `OTHER` is the
literal `"other"`. The five token lanes (`totalTokens` independent of the four counters),
exact cost and the estimated flag are carried explicitly. Canonical emission order is
checked by the Odin tests. -/

def IDENTITY_GROUP_LIMIT : Nat := 1024

/-- Model id of the literal `"other"`. -/
def OTHER : Nat := 0

structure FRow where
  model       : Nat
  rank        : Nat   -- position in the global ranking of non-`OTHER` rows
  input       : Nat
  output      : Nat
  creation    : Nat
  read        : Nat
  totalTokens : Nat
  cost        : Nat
  estimated   : Bool
  deriving DecidableEq, Repr

structure FSum where
  input       : Nat
  output      : Nat
  creation    : Nat
  read        : Nat
  totalTokens : Nat
  cost        : Nat
  estimated   : Bool
  deriving DecidableEq, Repr

def FSum.zero : FSum := ⟨0, 0, 0, 0, 0, 0, false⟩

def FSum.add (a b : FSum) : FSum :=
  ⟨a.input + b.input, a.output + b.output, a.creation + b.creation, a.read + b.read,
   a.totalTokens + b.totalTokens, a.cost + b.cost, a.estimated || b.estimated⟩

theorem FSum.add_assoc (a b c : FSum) : (a.add b).add c = a.add (b.add c) := by
  cases a; cases b; cases c
  simp only [FSum.add]
  congr 1 <;> first | omega | exact Bool.or_assoc _ _ _

theorem FSum.add_comm (a b : FSum) : a.add b = b.add a := by
  cases a; cases b
  simp only [FSum.add]
  congr 1 <;> first | omega | exact Bool.or_comm _ _

theorem FSum.zero_add (a : FSum) : FSum.zero.add a = a := by
  cases a; simp [FSum.zero, FSum.add]

theorem FSum.add_zero (a : FSum) : a.add FSum.zero = a := by
  cases a; simp [FSum.zero, FSum.add]

def FRow.toSum (r : FRow) : FSum :=
  ⟨r.input, r.output, r.creation, r.read, r.totalTokens, r.cost, r.estimated⟩

def sumF : List FRow → FSum
  | [] => FSum.zero
  | r :: rs => r.toSum.add (sumF rs)

theorem sumF_append (xs ys : List FRow) : sumF (xs ++ ys) = (sumF xs).add (sumF ys) := by
  induction xs with
  | nil => simp [sumF, FSum.zero_add]
  | cons x xs ih => simp [sumF, ih, FSum.add_assoc]

/-- The coalesced `"other"` row of a folded remainder (cost, lanes and estimated summed). -/
def coalesce (rs : List FRow) : FRow :=
  let t := sumF rs
  ⟨OTHER, 0, t.input, t.output, t.creation, t.read, t.totalTokens, t.cost, t.estimated⟩

theorem coalesce_toSum (rs : List FRow) : (coalesce rs).toSum = sumF rs := by
  cases h : sumF rs; simp [coalesce, FRow.toSum, h]

/-- A row stays verbatim iff it is a named model inside the global top `free`. -/
def isKept (free : Nat) (r : FRow) : Bool := r.model != OTHER && decide (r.rank < free)

/-- One key group: kept rows verbatim plus at most one coalesced `"other"` row. -/
def foldKey (free : Nat) (rows : List FRow) : List FRow :=
  rows.filter (isKept free) ++
    (let rest := rows.filter (fun r => !isKept free r)
     if rest.isEmpty then [] else [coalesce rest])

/-- Every key group of the projection. -/
def foldGroups (free : Nat) (groups : List (List FRow)) : List FRow :=
  groups.flatMap (foldKey free)

theorem sumF_partition (p : FRow → Bool) (rows : List FRow) :
    (sumF (rows.filter p)).add (sumF (rows.filter (fun r => !p r))) = sumF rows := by
  induction rows with
  | nil => simp [sumF, FSum.add, FSum.zero]
  | cons r rs ih =>
    by_cases h : p r = true
    · simp [h, sumF, FSum.add_assoc, ih]
    · have hf : p r = false := Bool.eq_false_iff.mpr h
      rw [List.filter_cons_of_neg h, List.filter_cons_of_pos (by simp [hf])]
      simp only [sumF]
      rw [← ih, ← FSum.add_assoc, FSum.add_comm _ r.toSum, FSum.add_assoc]

/-- All five token lanes, exact cost and the estimated flag are conserved per key. -/
theorem foldKey_conserves (free : Nat) (rows : List FRow) :
    sumF (foldKey free rows) = sumF rows := by
  unfold foldKey
  by_cases h : (rows.filter (fun r => !isKept free r)).isEmpty = true
  · have e : rows.filter (fun r => !isKept free r) = [] := List.isEmpty_iff.mp h
    have hp := sumF_partition (isKept free) rows
    rw [e] at hp
    simp only [h, ↓reduceIte, List.append_nil]
    simpa [sumF, FSum.add_zero] using hp
  · have hf : (rows.filter (fun r => !isKept free r)).isEmpty = false := Bool.eq_false_iff.mpr h
    simp only [hf, Bool.false_eq_true, ↓reduceIte]
    rw [sumF_append]
    have hc : sumF [coalesce (rows.filter fun r => !isKept free r)] =
        sumF (rows.filter fun r => !isKept free r) := by
      simp [sumF, FSum.add_zero, coalesce_toSum]
    rw [hc]
    exact sumF_partition _ _

theorem foldGroups_conserves (free : Nat) (groups : List (List FRow)) :
    sumF (foldGroups free groups) = sumF groups.flatten := by
  induction groups with
  | nil => simp [foldGroups, sumF]
  | cons g gs ih =>
    simp only [foldGroups, List.flatMap_cons, List.flatten_cons, sumF_append] at ih ⊢
    rw [ih, foldKey_conserves]

/-- Even when the input holds a literal `"other"` (of any cost), a key emits at most one
    `"other"` row: kept rows are never `OTHER`, and everything else coalesces. -/
theorem foldKey_other_at_most_one (free : Nat) (rows : List FRow) :
    (foldKey free rows).countP (fun r => r.model == OTHER) ≤ 1 := by
  unfold foldKey
  rw [List.countP_append]
  have h0 : (rows.filter (isKept free)).countP (fun r => r.model == OTHER) = 0 := by
    rw [List.countP_eq_zero]
    intro r hr
    have := (List.mem_filter.mp hr).2
    simp [isKept] at this
    simp [this.1]
  rw [h0]
  by_cases h : (rows.filter (fun r => !isKept free r)).isEmpty = true <;> simp [h, coalesce]

/-- A literal `"other"` input row is always absorbed: the key emits exactly one `"other"`. -/
theorem foldKey_literal_other_coalesced (free : Nat) (rows : List FRow) (lit : FRow)
    (hl : lit ∈ rows) (ho : lit.model = OTHER) :
    (foldKey free rows).countP (fun r => r.model == OTHER) = 1 := by
  have hle := foldKey_other_at_most_one free rows
  have hnk : (rows.filter (fun r => !isKept free r)).isEmpty = false := by
    cases hr : rows.filter (fun r => !isKept free r) with
    | nil =>
      have : lit ∈ rows.filter (fun r => !isKept free r) := by
        simp [List.mem_filter, hl, isKept, ho]
      rw [hr] at this; cases this
    | cons _ _ => rfl
  unfold foldKey at hle ⊢
  rw [List.countP_append] at hle ⊢
  have h0 : (rows.filter (isKept free)).countP (fun r => r.model == OTHER) = 0 := by
    rw [List.countP_eq_zero]
    intro r hr
    have := (List.mem_filter.mp hr).2
    simp [isKept] at this
    simp [this.1]
  rw [h0]
  simp [hnk, coalesce]

theorem foldKey_card (free : Nat) (rows : List FRow) :
    (foldKey free rows).length ≤ (rows.filter (isKept free)).length + 1 := by
  unfold foldKey
  by_cases h : (rows.filter (fun r => !isKept free r)).isEmpty = true <;> simp [h]

theorem foldGroups_card (free : Nat) (groups : List (List FRow)) :
    (foldGroups free groups).length ≤ (groups.flatten.filter (isKept free)).length + groups.length := by
  induction groups with
  | nil => simp [foldGroups]
  | cons g gs ih =>
    simp only [foldGroups, List.flatMap_cons, List.length_append, List.flatten_cons,
      List.filter_append, List.length_cons] at ih ⊢
    have := foldKey_card free g
    omega

/-- Kept rows are bounded by `free` when the global ranks of the named rows are distinct. -/
theorem kept_le_free (free : Nat) (rows : List FRow)
    (hnd : ((rows.filter (fun r => r.model != OTHER)).map FRow.rank).Nodup) :
    (rows.filter (isKept free)).length ≤ free := by
  have hsplit : rows.filter (isKept free) =
      (rows.filter (fun r => r.model != OTHER)).filter (fun r => decide (r.rank < free)) := by
    rw [List.filter_filter]
    apply List.filter_congr
    intro r _
    simp [isKept, Bool.and_comm]
  have hsub : ((rows.filter (isKept free)).map FRow.rank).Sublist
      ((rows.filter (fun r => r.model != OTHER)).map FRow.rank) := by
    rw [hsplit]; exact (List.filter_sublist).map _
  have hnd2 := hsub.nodup hnd
  have hin : ∀ x ∈ (rows.filter (isKept free)).map FRow.rank, x ∈ List.range free := by
    intro x hx
    obtain ⟨r, hr, rfl⟩ := List.mem_map.mp hx
    have := (List.mem_filter.mp hr).2
    simp [isKept] at this
    simpa [List.mem_range] using this.2
  have := hnd2.length_le_of_subset (fun x hx => hin x hx)
  simpa using this

/-- The 1024-cell bound is derived, not assumed: with `free = limit - |K|`, one reserved slot
    per key and distinct named ranks, the folded projection emits at most `limit` rows. -/
theorem foldGroups_card_le_limit (groups : List (List FRow))
    (hkeys : groups.length ≤ IDENTITY_GROUP_LIMIT)
    (hnd : ((groups.flatten.filter (fun r => r.model != OTHER)).map FRow.rank).Nodup) :
    (foldGroups (IDENTITY_GROUP_LIMIT - groups.length) groups).length ≤ IDENTITY_GROUP_LIMIT := by
  have h1 := foldGroups_card (IDENTITY_GROUP_LIMIT - groups.length) groups
  have h2 := kept_le_free (IDENTITY_GROUP_LIMIT - groups.length) groups.flatten hnd
  omega

/-- Ranking comparator: cost desc, total tokens desc, model asc. -/
def rankBefore (a b : FRow) : Prop :=
  b.cost < a.cost ∨ (a.cost = b.cost ∧ (b.totalTokens < a.totalTokens ∨
    (a.totalTokens = b.totalTokens ∧ a.model ≤ b.model)))

/-- Top-k dominance of the production selection: when `ranked` is sorted under `rankBefore`
    and each row's `rank` is its index, every kept row (`rank < free`) ranks at or above
    every folded named row (`rank ≥ free`). -/
theorem kept_ranks_before_folded (ranked : List FRow) (free : Nat)
    (hsorted : ranked.Pairwise rankBefore)
    (hidx : ∀ i (h : i < ranked.length), (ranked[i]'h).rank = i) :
    ∀ a ∈ ranked, ∀ b ∈ ranked, a.rank < free → free ≤ b.rank → rankBefore a b := by
  intro a ha b hb hak hbf
  obtain ⟨i, hi, rfl⟩ := List.getElem_of_mem ha
  obtain ⟨j, hj, rfl⟩ := List.getElem_of_mem hb
  rw [hidx i hi] at hak
  rw [hidx j hj] at hbf
  exact (List.pairwise_iff_getElem.mp hsorted) i j hi hj (by omega)

/-- Boundary witness: `free = 1`; a literal `"other"` (cost 100) competes with a named
    high-cost model `7` (rank 0, cost 50) and a cheap model `8` (rank 1, cost 10). The
    named model keeps its row; the literal `"other"` and the cheap model share ONE
    `"other"` row (lanes, cost and estimated summed) - no duplicate. -/
theorem b5_literal_other_witness :
    foldKey 1
      [ ⟨7, 0, 5, 6, 7, 8, 26, 50, false⟩,
        ⟨OTHER, 0, 70, 1, 2, 3, 76, 100, true⟩,
        ⟨8, 1, 1, 1, 1, 1, 4, 10, false⟩ ]
    = [ ⟨7, 0, 5, 6, 7, 8, 26, 50, false⟩,
        ⟨OTHER, 0, 71, 2, 3, 4, 80, 110, true⟩ ] := by
  decide

end GaugeApp
