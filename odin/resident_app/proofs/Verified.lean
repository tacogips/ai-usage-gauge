/-
Resident policy: total pure model of odin/resident_app/policy/transition.odin.

Counters are mathematical naturals; the Odin executor refuses at M = 2^64 - 1
(`reply` is only reachable after `decide` has refused serial = M).
This file proves the scalar policy only. It says nothing about native delivery,
memory safety or GPU completion. No `sorry`, no axioms beyond the Lean core.
-/
set_option linter.unusedVariables false
set_option linter.unusedSimpArgs false
namespace Resident

def M : Nat := 18446744073709551615

inductive Phase where
  | Idle | Preparing | Issued | Live | Closing | Draining | Retired | Returned | Done
  deriving DecidableEq, Repr, Inhabited

inductive QuitSource where
  | None | Tray | Source | Hook | Fatal
  deriving DecidableEq, Repr, Inhabited

inductive Action where
  | Wait | Open | Close | Quit
  deriving DecidableEq, Repr, Inhabited

inductive Kind where
  | None | OpenDashboard | Refresh | OpenSettings | ClearRefreshOverride
  | SetLaunchAtLogin | SetShowCost | SetBudgetDisplay | SetPieMask | SetRatioMask | Quit
  deriving DecidableEq, Repr, Inhabited

structure Intent where
  kind : Kind := .None
  flag : Bool := false
  mask : Nat := 0
  /-- Mirrors `policy.Intent.deferred_display`: the host defers the display refresh,
      so the model preference bookkeeping is not marked dirty. -/
  deferredDisplay : Bool := false
  deriving DecidableEq, Repr, Inhabited

inductive Fault where
  | None | Input | Publish | Attempt | Exhausted | Protocol | Terminal | Cleanup
  deriving DecidableEq, Repr, Inhabited

inductive HostResult where
  | Ok | Drop | InvalidInput | ReplaceFailed | Lost | Fatal
  deriving DecidableEq, Repr, Inhabited

inductive Op where
  | Init | Attach | Idle | Live | Draining | Ended | Pump | Hook | Poll | Source
  | Offer | Update | Decide | Prepared | Correct | Resync | Applied | Reply
  | Released | Fail | Return | Invalidated
  deriving DecidableEq, Repr, Inhabited

structure State where
  phase : Phase := .Idle
  serial : Nat := 0
  outstanding : Nat := 0
  accepted : Nat := 0
  applied : Nat := 0
  ended : Nat := 0
  released : Nat := 0
  pendingOpen : Bool := false
  quitting : Bool := false
  initialized : Bool := false
  attached : Bool := false
  invalidateClaimed : Bool := false
  clean : Bool := false
  modelToggle : Bool := false
  modelPrefsDirty : Bool := false
  trayModelClosed : Bool := false
  hostBehind : Bool := false
  resyncUsed : Bool := false
  quitSource : QuitSource := .None
  first : Fault := .None
  terminal : Fault := .None
  request : Action := .Wait
  candidate : Nat := 0
  prepared : Bool := false
  closeDue : Bool := false
  pollDue : Bool := false
  routeDue : Bool := false
  releaseClaimed : Bool := false
  returning : Bool := false
  deriving DecidableEq, Repr, Inhabited

structure Input where
  op : Op := .Idle
  attempt : Nat := 0
  revision : Nat := 0
  command : Action := .Wait
  intent : Intent := {}
  host : HostResult := .Ok
  fault : Fault := .None
  consumed : Bool := false
  committed : Bool := false
  behind : Bool := false
  toggle : Bool := false
  quit : Bool := false
  changed : Bool := false
  ok : Bool := false
  detached : Bool := false
  deriving DecidableEq, Repr, Inhabited

structure Effects where
  poll : Bool := false
  notify : Bool := false
  update : Bool := false
  correct : Bool := false
  resync : Bool := false
  prepare : Bool := false
  rollback : Bool := false
  apply : Bool := false
  display : Bool := false
  retire : Bool := false
  release : Bool := false
  invalidate : Bool := false
  respond : Bool := false
  rejected : Bool := false
  coalesced : Bool := false
  canceled : Bool := false
  toggle : Bool := false
  intent : Intent := {}
  reply : Action := .Wait
  serial : Nat := 0
  revision : Nat := 0
  fault : Fault := .None
  deriving DecidableEq, Repr, Inhabited

abbrev SE := State × Effects

-- ---- helpers (mirror the private Odin procedures) -------------------------

def ordinary : Phase → Bool
  | .Idle | .Issued | .Live | .Closing | .Draining => true
  | .Preparing | .Retired | .Returned | .Done => false

def isFatal : Fault → Bool
  | .Input | .Exhausted | .Protocol | .Terminal | .Cleanup => true
  | .None | .Publish | .Attempt => false

def nonzero (f d : Fault) : Fault := if f = .None then d else f

def firstOf (old f : Fault) : Fault := if old = .None then f else old

def record (n : State) (f : Fault) : State :=
  if n.first = .None then { n with first := f } else n

def quitS (n : State) (src : QuitSource) : State :=
  { n with
    quitting := true
    quitSource := (if n.quitSource = .None then src else n.quitSource)
    pendingOpen := false
    request := .Quit
    candidate := 0 }

def fatalS (p : SE) (f : Fault) : SE :=
  let n := record p.1 f
  let n := { n with terminal := firstOf n.terminal f }
  (quitS n .Fatal, { p.2 with fault := f })

def protoS (s : State) : SE := fatalS (s, {}) .Protocol

def hostFatal (p : SE) (h : HostResult) : SE :=
  match h with
  | .Lost => fatalS ({ p.1 with attached := false }, p.2) .Protocol
  | .Fatal => fatalS p .Terminal
  | .Ok | .Drop | .InvalidInput | .ReplaceFailed => p

def wantResync (p : SE) : SE :=
  if p.1.quitting then p
  else if p.1.resyncUsed then fatalS p .Protocol
  else (p.1, { p.2 with resync := true })

def closeout (p : SE) : SE :=
  if p.1.initialized = false then ({ p.1 with phase := .Done }, p.2)
  else if p.1.invalidateClaimed = false then
    ({ p.1 with invalidateClaimed := true }, { p.2 with invalidate := true })
  else p

def rank : Action → Nat
  | .Wait => 0 | .Open => 1 | .Close => 2 | .Quit => 3

def merge (a b : Action) : Action := if rank b ≤ rank a then a else b

def desired (s : State) : Bool :=
  if s.quitting || s.trayModelClosed then false
  else match s.phase with
    | .Idle => (s.request = .Open || s.pendingOpen) && s.request ≠ .Close
    | .Closing | .Draining | .Retired => false
    | .Preparing | .Issued | .Live => s.request ≠ .Close
    | .Returned | .Done => false

def route (n : State) (i : Intent) : State :=
  match i.kind with
  | .None | .Refresh | .OpenSettings | .SetLaunchAtLogin => n
  | .OpenDashboard => { n with request := merge n.request .Open, modelToggle := true }
  | .ClearRefreshOverride | .SetShowCost | .SetBudgetDisplay | .SetPieMask | .SetRatioMask =>
      if i.deferredDisplay then n else { n with modelPrefsDirty := true }
  | .Quit => quitS { n with trayModelClosed := true } .Tray

def beginTurn (n : State) : State :=
  { n with
    request := .Wait
    closeDue := n.closeDue && decide (n.phase = .Closing)
    resyncUsed := false
    pollDue := true
    routeDue := false }

/-- One authoritative correction takes precedence over one resync; never when quitting. -/
def reconcileS (p : SE) : SE :=
  if p.1.quitting then p
  else
    let want := desired p.1
    if (p.1.modelToggle ≠ want || p.1.modelPrefsDirty) && !p.1.trayModelClosed then
      (p.1, { p.2 with correct := true, toggle := want })
    else if p.1.hostBehind then wantResync p else p

def decideS (p : SE) : SE :=
  let n := p.1
  let e := p.2
  if n.quitting then p
  else
    match n.phase with
    | .Preparing | .Returned | .Done => p
    | .Idle =>
        let canc := n.request = .Close && n.pendingOpen
        let n := if n.request = .Close then { n with pendingOpen := false } else n
        let e := if canc then { e with canceled := true } else e
        if (n.request = .Open || n.pendingOpen) && n.request ≠ .Close then
          if n.serial = M then fatalS (n, e) .Exhausted
          else ({ n with phase := .Preparing, pendingOpen := false, prepared := false },
                { e with prepare := true, revision := n.accepted })
        else reconcileS (n, e)
    | .Issued | .Live =>
        match n.request with
        | .Open => reconcileS (n, { e with coalesced := true })
        | .Close => reconcileS ({ n with phase := .Closing, closeDue := true }, e)
        | .Wait | .Quit =>
            if n.phase = Phase.Live && n.applied < n.accepted then
              (n, { e with apply := true, revision := n.accepted })
            else reconcileS (n, e)
    | .Closing | .Draining | .Retired =>
        let (n, e) :=
          match n.request with
          | .Open => ({ n with pendingOpen := true },
                      if n.pendingOpen then { e with coalesced := true } else e)
          | .Close => ({ n with pendingOpen := false },
                       if n.pendingOpen then { e with canceled := true } else e)
          | .Wait | .Quit => (n, e)
        reconcileS (n, e)

def replyS (p : SE) : SE :=
  let n := p.1
  let e := { p.2 with respond := true }
  if n.quitting then
    if n.phase = .Preparing then
      ({ n with phase := .Idle, prepared := false }, { e with rollback := true, reply := .Quit })
    else (n, { e with reply := .Quit })
  else
    match n.phase with
    | .Preparing =>
        if n.prepared = false then (n, { e with reply := .Wait })
        else if n.hostBehind then
          let n := { n with phase := .Idle, prepared := false }
          let q := fatalS (n, { e with rollback := true }) .Protocol
          (q.1, { q.2 with reply := .Quit })
        else
          ({ n with serial := n.serial + 1, outstanding := n.serial + 1, applied := n.accepted,
                    prepared := false, phase := .Issued, request := .Wait },
           { e with serial := n.serial + 1, revision := n.accepted, reply := .Open })
    | .Closing =>
        if n.closeDue then ({ n with closeDue := false }, { e with reply := .Close }) else (n, e)
    | .Idle | .Issued | .Live | .Draining | .Retired | .Returned | .Done => (n, e)

-- ---- the transition -------------------------------------------------------

def step (s : State) (i : Input) : SE :=
  if s.phase = .Done then (s, {})
  else
    match i.op with
    | .Init =>
        if s.initialized || s.phase ≠ .Idle then (s, {})
        else if i.ok then ({ s with initialized := true }, {})
        else fatalS (s, {}) (nonzero i.fault .Terminal)
    | .Attach =>
        if !s.initialized || s.attached || s.phase ≠ .Idle then (s, {})
        else if i.ok then ({ s with attached := true }, {})
        else fatalS (s, {}) (nonzero i.fault .Terminal)
    | .Idle =>
        if i.attempt ≠ s.serial then protoS s
        else
          match s.phase with
          | .Idle =>
              if s.outstanding ≠ 0 || s.releaseClaimed then protoS s else (beginTurn s, {})
          | .Retired =>
              if s.releaseClaimed then (s, {})
              else ({ s with releaseClaimed := true }, { release := true, serial := s.serial })
          | _ => protoS s
    | .Live =>
        if i.attempt ≠ s.serial || s.outstanding ≠ s.serial then protoS s
        else
          match s.phase with
          | .Issued => (beginTurn { s with phase := .Live }, {})
          | .Live | .Closing => (beginTurn s, {})
          | _ => protoS s
    | .Draining =>
        if i.attempt ≠ s.serial || s.outstanding ≠ s.serial then protoS s
        else
          match s.phase with
          | .Issued | .Live | .Closing | .Draining => (beginTurn { s with phase := .Draining }, {})
          | _ => protoS s
    | .Ended =>
        if i.attempt ≠ s.serial || s.outstanding ≠ s.serial then protoS s
        else
          match s.phase with
          | .Issued | .Live | .Closing | .Draining =>
              let n : State :=
                { s with phase := .Retired, ended := s.serial, outstanding := 0, resyncUsed := false,
                         pollDue := false, routeDue := false, closeDue := false, request := .Wait }
              let p : SE := (n, { retire := true, serial := s.serial })
              let p :=
                if i.fault ≠ .None then
                  let q : SE := (record p.1 i.fault, { p.2 with fault := i.fault })
                  if isFatal i.fault then fatalS q i.fault else q
                else p
              reconcileS p
          | _ => protoS s
    | .Pump =>
        if !ordinary s.phase || !s.pollDue then (s, {})
        else
          let n := { s with pollDue := false }
          if !i.ok then fatalS (n, {}) (nonzero i.fault .Terminal)
          else if s.attached && !s.hostBehind && !s.quitting then
            ({ n with routeDue := true }, { poll := true })
          else (n, {})
    | .Hook =>
        if i.attempt ≠ s.serial || s.outstanding ≠ s.serial then (s, {})
        else
          match s.phase with
          | .Issued | .Live | .Closing | .Draining =>
              let failed := i.fault ≠ .None
              let n := if failed then record s i.fault else s
              let e : Effects := if failed then { fault := i.fault } else {}
              let n := if failed && s.phase = .Live then { n with phase := .Closing, closeDue := true } else n
              let n :=
                if i.quit then
                  { n with quitting := true,
                           quitSource := (if n.quitSource = .None then .Hook else n.quitSource),
                           pendingOpen := false, request := .Quit }
                else n
              let e := if i.changed && s.phase = .Live && !failed && !n.quitting
                       then { e with display := true } else e
              (n, e)
          | _ => (s, {})
    | .Poll =>
        if !s.routeDue then (s, {})
        else
          let n := { s with routeDue := false }
          let p : SE :=
            match i.host with
            | .Ok | .Drop => ({ n with hostBehind := i.behind }, {})
            | .ReplaceFailed => (record { n with hostBehind := true } .Publish, { fault := .Publish })
            | .Lost => fatalS ({ n with attached := false }, {}) .Protocol
            | .InvalidInput => fatalS (n, {}) .Input
            | .Fatal => fatalS (n, {}) .Terminal
          if (i.host = .Ok || i.host = .ReplaceFailed) && i.consumed && i.committed
              && i.intent.kind ≠ .None then
            (route p.1 i.intent, { p.2 with notify := true, intent := i.intent })
          else p
    | .Source =>
        if s.quitting || !ordinary s.phase then (s, { canceled := s.quitting })
        else
          match i.command with
          | .Wait => (s, {})
          | .Quit => (quitS s .Source, {})
          | .Open | .Close =>
              if i.attempt ≠ s.serial then (s, { rejected := true })
              else ({ s with request := merge s.request i.command }, {})
    | .Offer =>
        if s.quitting then (s, { canceled := true })
        else if !i.ok || i.revision = 0 || i.revision ≤ s.accepted then (s, { rejected := true })
        else ({ s with candidate := i.revision },
              { update := true, revision := i.revision, toggle := desired s })
    | .Update =>
        if s.candidate = 0 then (s, {})
        else
          let n := { s with candidate := 0 }
          let p : SE :=
            if i.committed then
              let n := { n with accepted := s.candidate, modelToggle := i.toggle,
                                modelPrefsDirty := false,
                                hostBehind := i.behind || decide (i.host = .ReplaceFailed) }
              if i.host = .ReplaceFailed then (record n .Publish, { fault := .Publish })
              else (n, {})
            else if i.host = .InvalidInput then (record n .Input, { rejected := true, fault := .Input })
            else (n, { rejected := true })
          hostFatal p i.host
    | .Decide => decideS (s, {})
    | .Prepared =>
        if s.phase ≠ .Preparing then (s, {})
        else if i.ok && !s.quitting && s.request ≠ .Close then
          reconcileS ({ s with prepared := true }, {})
        else
          let n := { s with prepared := false, phase := .Idle, request := .Wait, pendingOpen := false }
          let p : SE :=
            if !i.ok then (record n .Attempt, { rollback := true, fault := .Attempt })
            else (n, { rollback := true, canceled := true })
          reconcileS p
    | .Correct =>
        let p : SE :=
          if i.committed then
            let n := { s with modelToggle := i.toggle, modelPrefsDirty := false,
                              hostBehind := i.behind || decide (i.host = .ReplaceFailed) }
            if i.host = .ReplaceFailed then (record n .Publish, { fault := .Publish })
            else (n, {})
          else fatalS (s, {}) .Input
        let p := hostFatal p i.host
        if p.1.hostBehind && !p.1.quitting && p.1.phase ≠ .Done then wantResync p else p
    | .Resync =>
        let n := { s with resyncUsed := true }
        if !i.ok then fatalS (n, {}) .Terminal
        else if i.behind then fatalS ({ n with hostBehind := true }, {}) .Protocol
        else ({ n with hostBehind := false }, {})
    | .Applied =>
        if s.phase ≠ .Live || s.quitting then (s, {})
        else if i.ok then
          if s.applied < s.accepted then
            reconcileS ({ s with applied := s.accepted }, { display := i.changed })
          else reconcileS (s, {})
        else reconcileS (record { s with phase := .Closing, closeDue := true } .Attempt, { fault := .Attempt })
    | .Reply => replyS (s, {})
    | .Released =>
        if s.phase ≠ .Retired || !s.releaseClaimed || i.attempt ≠ s.serial then (s, {})
        else
          let n := { s with released := s.serial, releaseClaimed := false, applied := 0,
                            prepared := false, phase := .Idle }
          if s.returning then closeout ({ n with phase := .Returned }, {}) else (n, {})
    | .Fail =>
        let p : SE := (record s i.fault, { fault := i.fault })
        if isFatal i.fault then fatalS p i.fault else p
    | .Return =>
        let n := { s with returning := true, pollDue := false, routeDue := false }
        let p : SE :=
          if i.fault ≠ .None then
            let n := record n i.fault
            ({ n with terminal := if isFatal i.fault then firstOf n.terminal i.fault else n.terminal },
             { fault := i.fault })
          else (n, {})
        let p : SE :=
          if !i.ok && i.fault = .None then
            let n := record p.1 .Terminal
            ({ n with terminal := firstOf n.terminal .Terminal }, p.2)
          else p
        if s.outstanding ≠ 0 then
          let n := record p.1 .Protocol
          closeout ({ n with terminal := firstOf n.terminal .Protocol, phase := .Returned },
                    { p.2 with fault := .Protocol })
        else if s.phase = .Retired then
          if s.releaseClaimed then p
          else ({ p.1 with releaseClaimed := true }, { p.2 with release := true, serial := s.serial })
        else
          let e := if s.phase = .Preparing then { p.2 with rollback := true } else p.2
          let n := if s.phase = .Preparing then { p.1 with prepared := false } else p.1
          closeout ({ n with phase := .Returned }, e)
    | .Invalidated =>
        if s.phase ≠ .Returned || !s.invalidateClaimed then (s, {})
        else
          let good := i.ok && (i.detached || !s.attached)
          let n := { s with attached := false, clean := good, phase := .Done }
          if good then (n, {})
          else (record { n with terminal := firstOf n.terminal .Cleanup } .Cleanup, { fault := .Cleanup })

-- ---- invariants -----------------------------------------------------------

/-- Loan class of a phase: 0 no loan (Idle, Preparing), 1 outstanding loan
(Issued, Live, Closing, Draining), 2 retired storage, 3 returned or done. -/
def cls : Phase → Nat
  | .Idle | .Preparing => 0
  | .Issued | .Live | .Closing | .Draining => 1
  | .Retired => 2
  | .Returned | .Done => 3

/-- Counter relations: R ≤ E ≤ I ≤ R + 1, with the loan states tied to the phase class. -/
def Inv (s : State) : Prop :=
  s.released ≤ s.ended ∧ s.ended ≤ s.serial ∧ s.serial ≤ s.released + 1 ∧
  (cls s.phase = 0 →
      s.outstanding = 0 ∧ s.ended = s.serial ∧ s.released = s.serial) ∧
  (cls s.phase = 1 →
      s.outstanding = s.serial ∧ s.ended + 1 = s.serial ∧ s.released = s.ended) ∧
  (cls s.phase = 2 →
      s.outstanding = 0 ∧ s.ended = s.serial ∧ s.released + 1 = s.serial)

theorem inv_init : Inv ({} : State) := by
  simp [Inv, cls]

/-- Inv depends on the phase only through its loan class. -/
theorem inv_same {s t : State} (h : Inv s) (h1 : t.serial = s.serial)
    (h2 : t.outstanding = s.outstanding) (h3 : t.ended = s.ended)
    (h4 : t.released = s.released)
    (hp : cls t.phase = cls s.phase ∨ cls t.phase = 3) : Inv t := by
  obtain ⟨c1, c2, c3, ha, hb, hc⟩ := h
  unfold Inv
  rw [h1, h2, h3, h4]
  refine ⟨c1, c2, c3, ?_, ?_, ?_⟩ <;> intro hx <;> rcases hp with hp | hp <;> rw [hp] at hx
  all_goals first | exact ha hx | exact hb hx | exact hc hx | omega

/-- Exclusivity: 0 ≤ R ≤ E ≤ I ≤ R + 1 (naturals, so 0 ≤ R is structural). -/
theorem exclusivity {s : State} (h : Inv s) :
    s.released ≤ s.ended ∧ s.ended ≤ s.serial ∧ s.serial ≤ s.released + 1 :=
  ⟨h.1, h.2.1, h.2.2.1⟩


/-- Done is absorbing. -/
theorem step_done (s : State) (i : Input) (h : s.phase = .Done) : step s i = (s, {}) := by
  simp [step, h]

/-- Authority: an Open reply needs a prepared, synchronized, non-quitting preparation. -/
theorem reply_open_needs_prepared (n : State) (e : Effects)
    (hr : e.reply ≠ .Open) (h : (replyS (n, e)).2.reply = .Open) :
    n.phase = .Preparing ∧ n.prepared = true ∧ n.quitting = false ∧ n.hostBehind = false := by
  cases hq : n.quitting <;> cases hp : n.phase <;> simp [replyS, hq, hp, hr] at h ⊢
  case false.Preparing => cases ha : n.prepared <;> cases hb : n.hostBehind <;> simp_all
  case false.Closing => cases hc : n.closeDue <;> simp_all

/-- Quit is sticky. -/
theorem quitS_quitting (n : State) (src : QuitSource) : (quitS n src).quitting = true := by
  simp [quitS]

theorem quitS_clears_pending (n : State) (src : QuitSource) :
    (quitS n src).pendingOpen = false := by
  simp [quitS]

/-- No decision, hence no admission, correction or resync, once quitting. -/
theorem decide_quitting (p : SE) (h : p.1.quitting = true) : decideS p = p := by
  simp [decideS, h]

/-- Retirement: only the matching serial retires a loan; any other Ended is an
impossible driver boundary and a protocol fault. -/
theorem ended_stale (s : State) (i : Input) (hop : i.op = .Ended) (hd : s.phase ≠ .Done)
    (h : i.attempt ≠ s.serial) : step s i = protoS s := by
  simp [step, hd, hop, h]

/-- Release consumes one claim after retirement. -/
theorem released_requires_claim (s : State) (i : Input) (hop : i.op = .Released)
    (hd : s.phase ≠ .Done) (h : s.releaseClaimed = false) : step s i = (s, {}) := by
  simp [step, hd, hop, h]

/-- Freshness: a duplicate or decreasing snapshot revision never produces an update. -/
theorem offer_stale_rejected (s : State) (i : Input) (hop : i.op = .Offer)
    (hd : s.phase ≠ .Done) (hq : s.quitting = false) (h : i.revision ≤ s.accepted) :
    (step s i).2.update = false := by
  simp [step, hd, hop, hq, h]

/-- Authority: a poll without a grant routes nothing. -/
theorem poll_without_grant (s : State) (i : Input) (hop : i.op = .Poll)
    (hd : s.phase ≠ .Done) (h : s.routeDue = false) : step s i = (s, {}) := by
  simp [step, hd, hop, h]

-- ---- helper frame lemmas ---------------------------------------------------
-- Each helper leaves the loan counters, the phase and a few flags untouched.

@[simp] theorem record_fr (n : State) (f : Fault) :
    (record n f).phase = n.phase ∧ (record n f).serial = n.serial ∧
    (record n f).outstanding = n.outstanding ∧ (record n f).ended = n.ended ∧
    (record n f).released = n.released ∧ (record n f).routeDue = n.routeDue ∧
    (record n f).modelPrefsDirty = n.modelPrefsDirty ∧
    (record n f).invalidateClaimed = n.invalidateClaimed ∧
    (record n f).initialized = n.initialized ∧ (record n f).quitting = n.quitting := by
  unfold record; split <;> exact ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩

@[simp] theorem quitS_fr (n : State) (src : QuitSource) :
    (quitS n src).phase = n.phase ∧ (quitS n src).serial = n.serial ∧
    (quitS n src).outstanding = n.outstanding ∧ (quitS n src).ended = n.ended ∧
    (quitS n src).released = n.released ∧ (quitS n src).routeDue = n.routeDue ∧
    (quitS n src).modelPrefsDirty = n.modelPrefsDirty ∧
    (quitS n src).invalidateClaimed = n.invalidateClaimed ∧
    (quitS n src).initialized = n.initialized ∧ (quitS n src).first = n.first :=
  ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩

@[simp] theorem fatalS_fr (p : SE) (f : Fault) :
    (fatalS p f).1.phase = p.1.phase ∧ (fatalS p f).1.serial = p.1.serial ∧
    (fatalS p f).1.outstanding = p.1.outstanding ∧ (fatalS p f).1.ended = p.1.ended ∧
    (fatalS p f).1.released = p.1.released ∧ (fatalS p f).1.routeDue = p.1.routeDue ∧
    (fatalS p f).1.modelPrefsDirty = p.1.modelPrefsDirty ∧
    (fatalS p f).1.invalidateClaimed = p.1.invalidateClaimed ∧
    (fatalS p f).1.initialized = p.1.initialized ∧ (fatalS p f).1.quitting = true := by
  unfold fatalS; simp [quitS]

@[simp] theorem protoS_fr (s : State) :
    (protoS s).1.phase = s.phase ∧ (protoS s).1.serial = s.serial ∧
    (protoS s).1.outstanding = s.outstanding ∧ (protoS s).1.ended = s.ended ∧
    (protoS s).1.released = s.released ∧ (protoS s).1.routeDue = s.routeDue ∧
    (protoS s).1.modelPrefsDirty = s.modelPrefsDirty ∧
    (protoS s).1.invalidateClaimed = s.invalidateClaimed ∧
    (protoS s).1.initialized = s.initialized ∧ (protoS s).1.quitting = true := by
  unfold protoS fatalS; simp [quitS]

@[simp] theorem hostFatal_fr (p : SE) (h : HostResult) :
    (hostFatal p h).1.phase = p.1.phase ∧ (hostFatal p h).1.serial = p.1.serial ∧
    (hostFatal p h).1.outstanding = p.1.outstanding ∧ (hostFatal p h).1.ended = p.1.ended ∧
    (hostFatal p h).1.released = p.1.released ∧ (hostFatal p h).1.routeDue = p.1.routeDue ∧
    (hostFatal p h).1.modelPrefsDirty = p.1.modelPrefsDirty ∧
    (hostFatal p h).1.invalidateClaimed = p.1.invalidateClaimed ∧
    (hostFatal p h).1.initialized = p.1.initialized := by
  unfold hostFatal; (repeat' (first | split | dsimp only)) <;> simp_all

@[simp] theorem wantResync_fr (p : SE) :
    (wantResync p).1.phase = p.1.phase ∧ (wantResync p).1.serial = p.1.serial ∧
    (wantResync p).1.outstanding = p.1.outstanding ∧ (wantResync p).1.ended = p.1.ended ∧
    (wantResync p).1.released = p.1.released ∧ (wantResync p).1.routeDue = p.1.routeDue ∧
    (wantResync p).1.modelPrefsDirty = p.1.modelPrefsDirty ∧
    (wantResync p).1.invalidateClaimed = p.1.invalidateClaimed ∧
    (wantResync p).1.initialized = p.1.initialized := by
  unfold wantResync; (repeat' (first | split | dsimp only)) <;> simp_all

@[simp] theorem reconcileS_fr (p : SE) :
    (reconcileS p).1.phase = p.1.phase ∧ (reconcileS p).1.serial = p.1.serial ∧
    (reconcileS p).1.outstanding = p.1.outstanding ∧ (reconcileS p).1.ended = p.1.ended ∧
    (reconcileS p).1.released = p.1.released ∧ (reconcileS p).1.routeDue = p.1.routeDue ∧
    (reconcileS p).1.modelPrefsDirty = p.1.modelPrefsDirty ∧
    (reconcileS p).1.invalidateClaimed = p.1.invalidateClaimed ∧
    (reconcileS p).1.initialized = p.1.initialized := by
  unfold reconcileS; (repeat' (first | split | dsimp only)) <;> simp_all

@[simp] theorem route_fr (n : State) (i : Intent) :
    (route n i).phase = n.phase ∧ (route n i).serial = n.serial ∧
    (route n i).outstanding = n.outstanding ∧ (route n i).ended = n.ended ∧
    (route n i).released = n.released ∧ (route n i).routeDue = n.routeDue := by
  unfold route; (repeat' (first | split | dsimp only)) <;> simp_all

@[simp] theorem closeout_fr (p : SE) :
    (closeout p).1.serial = p.1.serial ∧ (closeout p).1.outstanding = p.1.outstanding ∧
    (closeout p).1.ended = p.1.ended ∧ (closeout p).1.released = p.1.released ∧
    (closeout p).1.routeDue = p.1.routeDue ∧
    (closeout p).1.modelPrefsDirty = p.1.modelPrefsDirty ∧
    (closeout p).1.initialized = p.1.initialized := by
  unfold closeout; (repeat' (first | split | dsimp only)) <;> simp_all

/-- Closing out a returned scope stays in the terminal loan class. -/
@[simp] theorem closeout_returned (p : SE) (h : p.1.phase = .Returned) :
    cls (closeout p).1.phase = 3 := by
  unfold closeout; (repeat' (first | split | dsimp only)) <;> simp_all [cls]

@[simp] theorem decideS_fr (p : SE) :
    (decideS p).1.serial = p.1.serial ∧ (decideS p).1.outstanding = p.1.outstanding ∧
    (decideS p).1.ended = p.1.ended ∧ (decideS p).1.released = p.1.released ∧
    (decideS p).1.routeDue = p.1.routeDue ∧
    (decideS p).1.modelPrefsDirty = p.1.modelPrefsDirty ∧
    (decideS p).1.invalidateClaimed = p.1.invalidateClaimed ∧
    (decideS p).1.initialized = p.1.initialized := by
  unfold decideS; (repeat' (first | split | dsimp only)) <;> simp_all

/-- Decide only moves Idle to Preparing or Issued/Live to Closing. -/
theorem decideS_cls (p : SE) :
    cls (decideS p).1.phase = cls p.1.phase ∨ cls (decideS p).1.phase = 3 := by
  unfold decideS; (repeat' (first | split | dsimp only)) <;> simp_all [cls]

/-- `decideS_cls` at the empty-effects argument used by `step`, stated on the projected form. -/
@[simp] theorem decideS_cls0 (s : State) :
    cls (decideS (s, {})).1.phase = cls s.phase ∨ cls (decideS (s, {})).1.phase = 3 :=
  decideS_cls (s, {})

-- ---- first-failure stickiness ----------------------------------------------

theorem record_first (n : State) (f : Fault) (h : n.first ≠ .None) :
    (record n f).first = n.first := by
  unfold record; simp [h]

theorem fatalS_first (p : SE) (f : Fault) (h : p.1.first ≠ .None) :
    (fatalS p f).1.first = p.1.first := by
  unfold fatalS; simp [record_first, h]

theorem protoS_first (s : State) (h : s.first ≠ .None) : (protoS s).1.first = s.first := by
  unfold protoS; exact fatalS_first _ _ h

theorem hostFatal_first (p : SE) (hh : HostResult) (h : p.1.first ≠ .None) :
    (hostFatal p hh).1.first = p.1.first := by
  unfold hostFatal; (repeat' (first | split | dsimp only)) <;> simp_all [fatalS_first]

theorem wantResync_first (p : SE) (h : p.1.first ≠ .None) :
    (wantResync p).1.first = p.1.first := by
  unfold wantResync; (repeat' (first | split | dsimp only)) <;> simp_all [fatalS_first]

theorem reconcileS_first (p : SE) (h : p.1.first ≠ .None) :
    (reconcileS p).1.first = p.1.first := by
  unfold reconcileS; (repeat' (first | split | dsimp only)) <;> simp_all [wantResync_first]

theorem closeout_first (p : SE) : (closeout p).1.first = p.1.first := by
  unfold closeout; (repeat' (first | split | dsimp only)) <;> simp_all

theorem decideS_first (p : SE) (h : p.1.first ≠ .None) :
    (decideS p).1.first = p.1.first := by
  unfold decideS; (repeat' (first | split | dsimp only)) <;> simp_all [fatalS_first, reconcileS_first]

theorem replyS_first (p : SE) (h : p.1.first ≠ .None) :
    (replyS p).1.first = p.1.first := by
  unfold replyS; (repeat' (first | split | dsimp only)) <;> simp_all [fatalS_first]

/-- A deferred-display preference intent leaves the dirty bookkeeping untouched. -/
theorem deferred_display_preserves_dirty (n : State) (i : Intent)
    (hd : i.deferredDisplay = true)
    (hk : i.kind = .ClearRefreshOverride ∨ i.kind = .SetShowCost ∨ i.kind = .SetBudgetDisplay ∨
          i.kind = .SetPieMask ∨ i.kind = .SetRatioMask) :
    (route n i).modelPrefsDirty = n.modelPrefsDirty := by
  unfold route
  rcases hk with h | h | h | h | h <;> simp [h, hd]

theorem route_first (n : State) (i : Intent) (h : n.first ≠ .None) :
    (route n i).first = n.first := by
  unfold route; (repeat' (first | split | dsimp only)) <;> simp_all

attribute [simp] record_first fatalS_first protoS_first hostFatal_first wantResync_first
  reconcileS_first closeout_first decideS_first replyS_first route_first

/-- The first recorded failure is sticky across every transition. -/
theorem first_sticky (s : State) (i : Input) (h : s.first ≠ .None) :
    (step s i).1.first = s.first := by
  unfold step
  (repeat' (first | split | dsimp only)) <;> simp_all (config := { maxDischargeDepth := 12 }) [beginTurn]

-- ---- effect frames ----------------------------------------------------------

@[simp] theorem fatalS_eff (p : SE) (f : Fault) :
    (fatalS p f).2.notify = p.2.notify ∧ (fatalS p f).2.invalidate = p.2.invalidate ∧
    (fatalS p f).2.correct = p.2.correct ∧ (fatalS p f).2.resync = p.2.resync ∧
    (fatalS p f).2.apply = p.2.apply := by
  unfold fatalS; simp

@[simp] theorem protoS_eff (s : State) :
    (protoS s).2.notify = false ∧ (protoS s).2.invalidate = false ∧
    (protoS s).2.correct = false ∧ (protoS s).2.resync = false ∧
    (protoS s).2.apply = false := by
  unfold protoS fatalS; simp

@[simp] theorem hostFatal_eff (p : SE) (h : HostResult) :
    (hostFatal p h).2.notify = p.2.notify ∧ (hostFatal p h).2.invalidate = p.2.invalidate := by
  unfold hostFatal; (repeat' (first | split | dsimp only)) <;> simp_all

@[simp] theorem wantResync_eff (p : SE) :
    (wantResync p).2.notify = p.2.notify ∧ (wantResync p).2.invalidate = p.2.invalidate ∧
    (wantResync p).2.apply = p.2.apply := by
  unfold wantResync; (repeat' (first | split | dsimp only)) <;> simp_all

@[simp] theorem reconcileS_eff (p : SE) :
    (reconcileS p).2.notify = p.2.notify ∧ (reconcileS p).2.invalidate = p.2.invalidate ∧
    (reconcileS p).2.apply = p.2.apply := by
  unfold reconcileS; (repeat' (first | split | dsimp only)) <;> simp_all

@[simp] theorem decideS_eff (p : SE) :
    (decideS p).2.notify = p.2.notify ∧ (decideS p).2.invalidate = p.2.invalidate := by
  unfold decideS; (repeat' (first | split | dsimp only)) <;> simp_all

@[simp] theorem replyS_eff (p : SE) :
    (replyS p).2.notify = p.2.notify ∧ (replyS p).2.invalidate = p.2.invalidate := by
  unfold replyS; (repeat' (first | split | dsimp only)) <;> simp_all

@[simp] theorem closeout_notify (p : SE) : (closeout p).2.notify = p.2.notify := by
  unfold closeout; (repeat' (first | split | dsimp only)) <;> simp_all

theorem closeout_invalidate_pre (p : SE) (hp : p.2.invalidate = false) :
    (closeout p).2.invalidate = true → p.1.invalidateClaimed = false := by
  unfold closeout; (repeat' (first | split | dsimp only)) <;> simp_all

theorem closeout_invalidate_post (p : SE) (hp : p.2.invalidate = false) :
    (closeout p).2.invalidate = true → (closeout p).1.invalidateClaimed = true := by
  unfold closeout; (repeat' (first | split | dsimp only)) <;> simp_all

@[simp] theorem closeout_inv_iff (p : SE) :
    (closeout p).2.invalidate = true ↔
      (p.2.invalidate = true ∨ (p.1.initialized = true ∧ p.1.invalidateClaimed = false)) := by
  unfold closeout; (repeat' (first | split | dsimp only)) <;> simp_all

@[simp] theorem closeout_claimed_iff (p : SE) :
    (closeout p).1.invalidateClaimed = true ↔
      (p.1.invalidateClaimed = true ∨ p.1.initialized = true) := by
  unfold closeout; (repeat' (first | split | dsimp only)) <;> simp_all

/-- A quitting scope ignores reconciliation entirely. -/
theorem reconcileS_quit_pre (p : SE) (h : p.1.quitting = true) : reconcileS p = p := by
  unfold reconcileS; simp [h]

attribute [simp] reconcileS_quit_pre

-- ---- loan invariant preserved by every transition ----------------------------

theorem replyS_inv (p : SE) (hs : Inv p.1) : Inv (replyS p).1 := by
  unfold replyS; (repeat' (first | split | dsimp only)) <;> simp_all [Inv, cls] <;> omega

/-- Operations that keep the loan counters and class (or enter the terminal class). -/
theorem step_fr (s : State) (i : Input) (hd : s.phase ≠ .Done) (h1 : i.op ≠ .Ended)
    (h2 : i.op ≠ .Released) (h3 : i.op ≠ .Reply) :
    (step s i).1.serial = s.serial ∧ (step s i).1.outstanding = s.outstanding ∧
    (step s i).1.ended = s.ended ∧ (step s i).1.released = s.released ∧
    (cls (step s i).1.phase = cls s.phase ∨ cls (step s i).1.phase = 3) := by
  unfold step
  (repeat' (first | split | dsimp only)) <;> simp_all [beginTurn, decideS_cls0] <;> try simp_all [cls]

theorem inv_step_ended (s : State) (i : Input) (hs : Inv s) (hd : s.phase ≠ .Done)
    (hop : i.op = .Ended) : Inv (step s i).1 := by
  obtain ⟨c1, c2, c3, ha, hb, hc⟩ := hs
  unfold step; (repeat' (first | split | dsimp only)) <;> simp_all [Inv, cls] <;> omega

/-- Frame of a `Released` step: counters keep their values; a real release sets
`released := serial` from a Retired scope and lands in loan class 0 or 3. -/
theorem step_released_fr (s : State) (i : Input) (hd : s.phase ≠ .Done)
    (hop : i.op = .Released) :
    (step s i).1.serial = s.serial ∧ (step s i).1.outstanding = s.outstanding ∧
    (step s i).1.ended = s.ended ∧
    ((step s i).1.released = s.released ∧
        (cls (step s i).1.phase = cls s.phase ∨ cls (step s i).1.phase = 3) ∨
     s.phase = .Retired ∧ (step s i).1.released = s.serial ∧
        (cls (step s i).1.phase = 0 ∨ cls (step s i).1.phase = 3)) := by
  unfold step
  (repeat' (first | split | dsimp only)) <;> simp_all [beginTurn] <;> try simp_all [cls]

theorem inv_step_released (s : State) (i : Input) (hs : Inv s) (hd : s.phase ≠ .Done)
    (hop : i.op = .Released) : Inv (step s i).1 := by
  obtain ⟨f1, f2, f3, f4⟩ := step_released_fr s i hd hop
  rcases f4 with ⟨f4, f5⟩ | ⟨hph, f4, f5⟩
  · exact inv_same hs f1 f2 f3 f4 f5
  · obtain ⟨c1, c2, c3, ha, hb, hc⟩ := hs
    obtain ⟨o1, o2, o3⟩ := hc (by simp [cls, hph])
    unfold Inv
    refine ⟨by omega, by omega, by omega, ?_, ?_, ?_⟩
    · intro hx
      refine ⟨?_, ?_, ?_⟩ <;> omega
    · intro hx
      rcases f5 with h | h <;> omega
    · intro hx
      rcases f5 with h | h <;> omega

theorem inv_step_reply (s : State) (i : Input) (hs : Inv s) (hd : s.phase ≠ .Done)
    (hop : i.op = .Reply) : Inv (step s i).1 := by
  unfold step
  split
  · simp_all
  · split
    all_goals first | exact replyS_inv (s, {}) hs | (exfalso; simp_all)

/-- Inv preservation across `step` for every operation. -/
theorem inv_step (s : State) (i : Input) (hs : Inv s) : Inv (step s i).1 := by
  by_cases hd : s.phase = .Done
  · simpa [step, hd] using hs
  · by_cases h1 : i.op = .Ended
    · exact inv_step_ended s i hs hd h1
    · by_cases h2 : i.op = .Released
      · exact inv_step_released s i hs hd h2
      · by_cases h3 : i.op = .Reply
        · exact inv_step_reply s i hs hd h3
        · obtain ⟨a, b, c, d, e⟩ := step_fr s i hd h1 h2 h3
          exact inv_same hs a b c d e

/-- Run a finite trace of inputs from a state. -/
def runL (s : State) : List Input → State
  | [] => s
  | i :: is => runL (step s i).1 is

/-- Finite-trace induction: the invariant holds along every trace. -/
theorem inv_trace (is : List Input) : ∀ s : State, Inv s → Inv (runL s is) := by
  induction is with
  | nil => intro s h; exact h
  | cons i is ih => intro s h; exact ih _ (inv_step s i h)

/-- Every state reachable from the zero state satisfies the invariant. -/
theorem inv_reachable (is : List Input) : Inv (runL {} is) :=
  inv_trace is {} inv_init

/-- Exclusivity along every trace: 0 ≤ R ≤ E ≤ I ≤ R + 1. -/
theorem exclusivity_reachable (is : List Input) :
    (runL {} is).released ≤ (runL {} is).ended ∧ (runL {} is).ended ≤ (runL {} is).serial ∧
    (runL {} is).serial ≤ (runL {} is).released + 1 :=
  exclusivity (inv_reachable is)

-- ---- routing authority ------------------------------------------------------

/-- A notification needs one consumed, committed, routable Poll with a grant. -/
theorem notify_authority (s : State) (i : Input) (hd : s.phase ≠ .Done)
    (h : (step s i).2.notify = true) :
    i.op = .Poll ∧ s.routeDue = true ∧ i.consumed = true ∧ i.committed = true ∧
    (i.host = .Ok ∨ i.host = .ReplaceFailed) ∧ i.intent.kind ≠ .None := by
  revert h
  unfold step
  (repeat' (first | split | dsimp only)) <;> simp_all [beginTurn]

/-- A Poll consumes its routing grant. -/
theorem poll_consumes_route (s : State) (i : Input) (hd : s.phase ≠ .Done)
    (hop : i.op = .Poll) : (step s i).1.routeDue = false := by
  unfold step; (repeat' (first | split | dsimp only)) <;> simp_all

/-- Accepted reprojection clears the optimistic preference dirt (Update). -/
theorem update_commit_clears_dirty (s : State) (i : Input) (hd : s.phase ≠ .Done)
    (hop : i.op = .Update) (hc : s.candidate ≠ 0) (hm : i.committed = true) :
    (step s i).1.modelPrefsDirty = false := by
  unfold step; (repeat' (first | split | dsimp only)) <;> simp_all

/-- Accepted reprojection clears the optimistic preference dirt (Correct). -/
theorem correct_commit_clears_dirty (s : State) (i : Input) (hd : s.phase ≠ .Done)
    (hop : i.op = .Correct) (hm : i.committed = true) :
    (step s i).1.modelPrefsDirty = false := by
  unfold step; (repeat' (first | split | dsimp only)) <;> simp_all

-- ---- quit, reconciliation and failed hooks ----------------------------------

/-- Quitting excludes correction and resync at Ended, Applied, Prepared and Decide. -/
theorem quitting_excludes_reconcile (s : State) (i : Input) (hd : s.phase ≠ .Done)
    (hop : i.op = .Ended ∨ i.op = .Applied ∨ i.op = .Prepared ∨ i.op = .Decide)
    (hq : s.quitting = true) :
    (step s i).2.correct = false ∧ (step s i).2.resync = false := by
  unfold step; (repeat' (first | split | dsimp only)) <;> simp_all [decideS]

/-- A fatal Ended fault quits first, so Ended then neither corrects nor resyncs. -/
theorem ended_fatal_no_correct (s : State) (i : Input) (hd : s.phase ≠ .Done)
    (hop : i.op = .Ended) (hf : isFatal i.fault = true) :
    (step s i).2.correct = false ∧ (step s i).2.resync = false := by
  unfold step; (repeat' (first | split | dsimp only)) <;> simp_all [isFatal]

/-- A failed Live hook closes the attempt in the same turn. -/
theorem failed_hook_closes (s : State) (i : Input) (hd : s.phase ≠ .Done)
    (hop : i.op = .Hook) (hph : s.phase = .Live) (ha : i.attempt = s.serial)
    (ho : s.outstanding = s.serial) (hf : i.fault ≠ .None) :
    (step s i).1.phase = .Closing := by
  unfold step; (repeat' (first | split | dsimp only)) <;> simp_all

/-- Decide in Closing never applies content. -/
theorem decide_closing_no_apply (p : SE) (hph : p.1.phase = .Closing)
    (ha : p.2.apply = false) : (decideS p).2.apply = false := by
  unfold decideS; (repeat' (first | split | dsimp only)) <;> simp_all

/-- Hence a failed Live hook is followed by a Decide without a live apply. -/
theorem failed_hook_then_decide_no_apply (s : State) (i : Input) (hd : s.phase ≠ .Done)
    (hop : i.op = .Hook) (hph : s.phase = .Live) (ha : i.attempt = s.serial)
    (ho : s.outstanding = s.serial) (hf : i.fault ≠ .None) :
    (decideS ((step s i).1, {})).2.apply = false :=
  decide_closing_no_apply _ (failed_hook_closes s i hd hop hph ha ho hf) rfl

/-- A queued reopen during Closing, Draining or Retired never labels the tray Close. -/
theorem desired_closing_false (s : State)
    (h : s.phase = .Closing ∨ s.phase = .Draining ∨ s.phase = .Retired) : desired s = false := by
  rcases h with h | h | h <;> simp [desired, h]

-- ---- teardown at most once --------------------------------------------------

/-- Invalidate is authorized only when it was not claimed before, and claims it. -/
theorem invalidate_once (s : State) (i : Input) (hd : s.phase ≠ .Done)
    (h : (step s i).2.invalidate = true) :
    s.invalidateClaimed = false ∧ (step s i).1.invalidateClaimed = true := by
  revert h
  unfold step
  (repeat' (first | split | dsimp only)) <;> simp_all [closeout_inv_iff, closeout_claimed_iff]

/-- Invalidated records cleanup only from Returned with a claim. -/
theorem invalidated_requires_claim (s : State) (i : Input) (hop : i.op = .Invalidated)
    (hd : s.phase ≠ .Done) (h : ¬(s.phase = .Returned ∧ s.invalidateClaimed = true)) :
    step s i = (s, {}) := by
  by_cases hp : s.phase = .Returned
  · have hc : s.invalidateClaimed = false := by simpa [hp] using h
    simp [step, hd, hop, hp, hc]
  · simp [step, hd, hop, hp]

-- ---- near-limit family and positive reachability ------------------------------

/-- The reviewed near-limit cut: startup done and every attempt released. -/
def near (b : Nat) : State :=
  { initialized := true, attached := true, serial := b, ended := b, released := b, accepted := b }

def nearOpen (b : Nat) : List Input :=
  [ { op := .Idle, attempt := b }, { op := .Source, command := .Open, attempt := b },
    { op := .Decide }, { op := .Prepared, ok := true }, { op := .Reply } ]

/-- For every serial below the limit a fresh Open issues the next serial. -/
theorem near_open_issues (b : Nat) (hb : b < M) :
    (runL (near b) (nearOpen b)).phase = .Issued ∧
    (runL (near b) (nearOpen b)).serial = b + 1 ∧
    (runL (near b) (nearOpen b)).outstanding = b + 1 := by
  have hne : b ≠ M := by omega
  simp [runL, nearOpen, near, step, beginTurn, decideS, reconcileS, replyS, desired, merge,
    rank, ordinary, hne]

/-- At the limit an Open is refused with exhaustion and quits before allocation. -/
theorem near_exhausted :
    (runL (near M) [{ op := .Idle, attempt := M }, { op := .Source, command := .Open, attempt := M },
      { op := .Decide }]).quitting = true ∧
    (runL (near M) [{ op := .Idle, attempt := M }, { op := .Source, command := .Open, attempt := M },
      { op := .Decide }]).terminal = .Exhausted := by
  simp [runL, near, step, beginTurn, decideS, fatalS, record, quitS, firstOf, merge, rank, ordinary]

/-- The near-limit cut satisfies the counter invariant for every serial. -/
theorem inv_near (b : Nat) : Inv (near b) := by
  unfold Inv
  simp [near, cls]

/-- Quiescent state at serial `k` with accepted revision `a`; `near b = quiet b b`. -/
def quiet (k a : Nat) : State :=
  { initialized := true, attached := true, serial := k, ended := k, released := k, accepted := a }

theorem near_eq_quiet (b : Nat) : near b = quiet b b := rfl

theorem runL_append (s : State) (xs ys : List Input) :
    runL s (xs ++ ys) = runL (runL s xs) ys := by
  induction xs generalizing s with
  | nil => rfl
  | cons x xs ih => exact ih (step s x).1

/-- Startup accepting a (skipped) initial revision `a`. -/
def startupAt (a : Nat) : List Input :=
  [ { op := .Init, ok := true }, { op := .Attach, ok := true },
    { op := .Offer, revision := a, ok := true }, { op := .Update, committed := true } ]

set_option maxRecDepth 100000 in
theorem startup_quiet (a : Nat) (ha : 0 < a) : runL {} (startupAt a) = quiet 0 a := by
  have h0 : a ≠ 0 := by omega
  have h1 : ¬ a ≤ 0 := by omega
  simp [runL, startupAt, quiet, step, hostFatal, h0, h1]

/-- One successful open, close, retire and release cycle at serial `b`. -/
def cycleIn (b : Nat) : List Input :=
  nearOpen b ++
  [ { op := .Live, attempt := b + 1 },
    { op := .Source, command := .Close, attempt := b + 1 }, { op := .Decide },
    { op := .Reply }, { op := .Ended, attempt := b + 1 },
    { op := .Idle, attempt := b + 1 }, { op := .Released, attempt := b + 1 } ]

set_option maxRecDepth 100000 in
theorem cycle_step (b a : Nat) (hb : b < M) :
    runL (quiet b a) (cycleIn b) = quiet (b + 1) a := by
  have hne : b ≠ M := by omega
  simp [runL, cycleIn, nearOpen, quiet, step, beginTurn, decideS, reconcileS, replyS, desired,
    merge, rank, ordinary, hne]

/-- Every quiescent serial up to the limit is reachable from the zero state. -/
theorem quiet_reachable (a : Nat) :
    ∀ k : Nat, k ≤ M → ∃ is : List Input, runL (quiet 0 a) is = quiet k a := by
  intro k
  induction k with
  | zero => intro _; exact ⟨[], rfl⟩
  | succ k ih =>
    intro hk
    obtain ⟨is, h⟩ := ih (by omega)
    refine ⟨is ++ cycleIn k, ?_⟩
    rw [runL_append, h]
    exact cycle_step k a (by omega)

/-- Inductive reachability of the near-limit family from the zero state: for every positive
`b ≤ M`, accepting initial revision `b` and iterating `b` successful cycles reaches `near b`. -/
theorem near_reachable (b : Nat) (hpos : 0 < b) (hM : b ≤ M) :
    ∃ is : List Input, runL {} is = near b := by
  obtain ⟨is, h⟩ := quiet_reachable b b hM
  refine ⟨startupAt b ++ is, ?_⟩
  rw [runL_append, startup_quiet b hpos, h]
  rfl

def exStartup : List Input :=
  [ { op := .Init, ok := true }, { op := .Attach, ok := true },
    { op := .Offer, revision := 1, ok := true }, { op := .Update, committed := true } ]

def exOpen (k : Nat) : List Input :=
  [ { op := .Idle, attempt := k }, { op := .Pump, ok := true },
    { op := .Poll, consumed := true, committed := true, intent := { kind := .OpenDashboard } },
    { op := .Source, command := .Open, attempt := k }, { op := .Decide },
    { op := .Prepared, ok := true }, { op := .Reply } ]

set_option maxRecDepth 100000

/-- Positive example: startup then an admitted open reaches Issued(1). -/
example : (runL {} (exStartup ++ exOpen 0)).phase = .Issued ∧
    (runL {} (exStartup ++ exOpen 0)).serial = 1 ∧
    (runL {} (exStartup ++ exOpen 0)).outstanding = 1 := by decide

/-- Stale Ended is a protocol fault, never a retirement. -/
example : (runL {} (exStartup ++ exOpen 0 ++ [{ op := .Ended, attempt := 7 }])).terminal
    = .Protocol := by decide

/-- Delayed drain: a reopen queued during Draining survives to Retired. -/
example : (runL {} (exStartup ++ exOpen 0 ++
      [ { op := .Live, attempt := 1 }, { op := .Draining, attempt := 1 },
        { op := .Source, command := .Open, attempt := 1 }, { op := .Decide },
        { op := .Draining, attempt := 1 }, { op := .Ended, attempt := 1 } ])).phase = .Retired ∧
    (runL {} (exStartup ++ exOpen 0 ++
      [ { op := .Live, attempt := 1 }, { op := .Draining, attempt := 1 },
        { op := .Source, command := .Open, attempt := 1 }, { op := .Decide },
        { op := .Draining, attempt := 1 }, { op := .Ended, attempt := 1 } ])).pendingOpen
      = true := by decide

/-- Quit while a reopen is pending clears it and is sticky. -/
example : (runL {} (exStartup ++ exOpen 0 ++
      [ { op := .Live, attempt := 1 }, { op := .Draining, attempt := 1 },
        { op := .Source, command := .Open, attempt := 1 }, { op := .Decide },
        { op := .Source, command := .Quit } ])).pendingOpen = false ∧
    (runL {} (exStartup ++ exOpen 0 ++
      [ { op := .Live, attempt := 1 }, { op := .Draining, attempt := 1 },
        { op := .Source, command := .Open, attempt := 1 }, { op := .Decide },
        { op := .Source, command := .Quit } ])).quitting = true := by decide

/-- Failed admission: rollback to Idle without advancing the serial. -/
example : (runL {} (exStartup ++
      [ { op := .Idle, attempt := 0 }, { op := .Source, command := .Open, attempt := 0 },
        { op := .Decide }, { op := .Prepared, ok := false } ])).phase = .Idle ∧
    (runL {} (exStartup ++
      [ { op := .Idle, attempt := 0 }, { op := .Source, command := .Open, attempt := 0 },
        { op := .Decide }, { op := .Prepared, ok := false } ])).first = .Attempt ∧
    (runL {} (exStartup ++
      [ { op := .Idle, attempt := 0 }, { op := .Source, command := .Open, attempt := 0 },
        { op := .Decide }, { op := .Prepared, ok := false } ])).serial = 0 := by decide

/-- Rejected init followed by recovery: first attempt ends with a failure, the retry
reaches a distinct serial and a second Ended with no terminal fault. -/
example : (runL {} (exStartup ++ exOpen 0 ++
      [ { op := .Ended, attempt := 1, fault := .Attempt }, { op := .Idle, attempt := 1 },
        { op := .Released, attempt := 1 } ] ++ exOpen 1 ++
      [ { op := .Live, attempt := 2 }, { op := .Ended, attempt := 2 } ])).first = .Attempt ∧
    (runL {} (exStartup ++ exOpen 0 ++
      [ { op := .Ended, attempt := 1, fault := .Attempt }, { op := .Idle, attempt := 1 },
        { op := .Released, attempt := 1 } ] ++ exOpen 1 ++
      [ { op := .Live, attempt := 2 }, { op := .Ended, attempt := 2 } ])).ended = 2 ∧
    (runL {} (exStartup ++ exOpen 0 ++
      [ { op := .Ended, attempt := 1, fault := .Attempt }, { op := .Idle, attempt := 1 },
        { op := .Released, attempt := 1 } ] ++ exOpen 1 ++
      [ { op := .Live, attempt := 2 }, { op := .Ended, attempt := 2 } ])).terminal = .None := by
  decide

/-- Committed but behind: a committed action survives a failed publication, is
reported, leaves the host behind and marks the preferences dirty. -/
example : (runL {} (exStartup ++ [ { op := .Idle, attempt := 0 }, { op := .Pump, ok := true },
      { op := .Poll, host := .ReplaceFailed, consumed := true, committed := true, behind := true,
        intent := { kind := .SetShowCost, flag := true } } ])).hostBehind = true ∧
    (runL {} (exStartup ++ [ { op := .Idle, attempt := 0 }, { op := .Pump, ok := true },
      { op := .Poll, host := .ReplaceFailed, consumed := true, committed := true, behind := true,
        intent := { kind := .SetShowCost, flag := true } } ])).first = .Publish ∧
    (runL {} (exStartup ++ [ { op := .Idle, attempt := 0 }, { op := .Pump, ok := true },
      { op := .Poll, host := .ReplaceFailed, consumed := true, committed := true, behind := true,
        intent := { kind := .SetShowCost, flag := true } } ])).modelPrefsDirty = true := by
  decide

end Resident
