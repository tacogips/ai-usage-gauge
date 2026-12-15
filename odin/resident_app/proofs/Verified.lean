/-
Resident policy: total pure model of odin/resident_app/policy/transition.odin.

Counters are mathematical naturals; the Odin executor refuses at M = 2^64 - 1
(`reply` is only reachable after `decide` has refused serial = M).
This file proves the scalar policy only. It says nothing about native delivery,
memory safety or GPU completion. No `sorry`, no axioms beyond the Lean core.
-/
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
  | None | OpenDashboard | CloseDashboard | Refresh | OpenSettings | ClearRefreshOverride
  | SetLaunchAtLogin | SetShowCost | SetBudgetDisplay | SetPieMask | SetRatioMask | Quit
  deriving DecidableEq, Repr, Inhabited

structure Intent where
  kind : Kind := .None
  flag : Bool := false
  mask : Nat := 0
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
    | .Idle | .Closing | .Draining | .Retired =>
        (s.request = .Open || s.pendingOpen) && s.request ≠ .Close
    | .Preparing | .Issued | .Live => s.request ≠ .Close
    | .Returned | .Done => false

def route (n : State) (i : Intent) : State :=
  match i.kind with
  | .None | .Refresh | .OpenSettings | .SetLaunchAtLogin => n
  | .OpenDashboard => { n with request := merge n.request .Open, modelToggle := true }
  | .CloseDashboard => { n with request := merge n.request .Close, modelToggle := false }
  | .ClearRefreshOverride | .SetShowCost | .SetBudgetDisplay | .SetPieMask | .SetRatioMask =>
      { n with modelPrefsDirty := true }
  | .Quit => quitS { n with trayModelClosed := true } .Tray

def beginTurn (n : State) : State :=
  { n with
    request := .Wait
    closeDue := n.closeDue && decide (n.phase = .Closing)
    resyncUsed := false
    pollDue := true
    routeDue := false }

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
        else
          let want := desired n
          if (n.modelToggle ≠ want || n.modelPrefsDirty) && !n.trayModelClosed then
            (n, { e with correct := true, toggle := want })
          else if n.hostBehind then wantResync (n, e) else (n, e)
    | .Issued | .Live =>
        let (n, e) :=
          match n.request with
          | .Open => (n, { e with coalesced := true })
          | .Close => ({ n with phase := .Closing, closeDue := true }, e)
          | .Wait | .Quit =>
              if n.phase = Phase.Live && n.applied < n.accepted then
                (n, { e with apply := true, revision := n.accepted })
              else (n, e)
        let want := desired n
        if (n.modelToggle ≠ want || n.modelPrefsDirty) && !n.trayModelClosed then
          (n, { e with correct := true, toggle := want })
        else if n.hostBehind then wantResync (n, e) else (n, e)
    | .Closing | .Draining | .Retired =>
        let (n, e) :=
          match n.request with
          | .Open => ({ n with pendingOpen := true },
                      if n.pendingOpen then { e with coalesced := true } else e)
          | .Close => ({ n with pendingOpen := false },
                       if n.pendingOpen then { e with canceled := true } else e)
          | .Wait | .Quit => (n, e)
        let want := desired n
        if (n.modelToggle ≠ want || n.modelPrefsDirty) && !n.trayModelClosed then
          (n, { e with correct := true, toggle := want })
        else if n.hostBehind then wantResync (n, e) else (n, e)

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
        match s.phase with
        | .Idle =>
            if s.outstanding ≠ 0 || s.releaseClaimed then (s, {}) else (beginTurn s, {})
        | .Retired =>
            if s.releaseClaimed then (s, {})
            else ({ s with releaseClaimed := true }, { release := true, serial := s.serial })
        | _ => (s, {})
    | .Live =>
        if i.attempt ≠ s.serial || s.outstanding ≠ s.serial then (s, {})
        else
          match s.phase with
          | .Issued => (beginTurn { s with phase := .Live }, {})
          | .Live | .Closing => (beginTurn s, {})
          | _ => (s, {})
    | .Draining =>
        if i.attempt ≠ s.serial || s.outstanding ≠ s.serial then (s, {})
        else
          match s.phase with
          | .Issued | .Live | .Closing | .Draining => (beginTurn { s with phase := .Draining }, {})
          | _ => (s, {})
    | .Ended =>
        if i.attempt ≠ s.serial || s.outstanding ≠ s.serial then (s, {})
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
              if !p.1.quitting && p.1.modelToggle && !p.1.trayModelClosed then
                (p.1, { p.2 with correct := true, toggle := false })
              else p
          | _ => (s, {})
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
          let n := { s with prepared := true }
          if !n.modelToggle && !n.trayModelClosed then (n, { correct := true, toggle := true })
          else if n.hostBehind then wantResync (n, {})
          else (n, {})
        else
          let n := { s with prepared := false, phase := .Idle, request := .Wait, pendingOpen := false }
          let p : SE :=
            if !i.ok then (record n .Attempt, { rollback := true, fault := .Attempt })
            else (n, { rollback := true, canceled := true })
          if p.1.modelToggle && !p.1.quitting && !p.1.trayModelClosed then
            (p.1, { p.2 with correct := true, toggle := false })
          else p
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
            ({ s with applied := s.accepted }, { display := i.changed })
          else (s, {})
        else (record { s with phase := .Closing, closeDue := true } .Attempt, { fault := .Attempt })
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

/-- Counter relations: R ≤ E ≤ I ≤ R + 1, with the loan states tied to the phase. -/
def Inv (s : State) : Prop :=
  s.released ≤ s.ended ∧ s.ended ≤ s.serial ∧ s.serial ≤ s.released + 1 ∧
  (s.phase = .Idle ∨ s.phase = .Preparing →
      s.outstanding = 0 ∧ s.ended = s.serial ∧ s.released = s.serial) ∧
  (s.phase = .Issued ∨ s.phase = .Live ∨ s.phase = .Closing ∨ s.phase = .Draining →
      s.outstanding = s.serial ∧ s.ended + 1 = s.serial ∧ s.released = s.ended) ∧
  (s.phase = .Retired →
      s.outstanding = 0 ∧ s.ended = s.serial ∧ s.released + 1 = s.serial)

theorem inv_init : Inv ({} : State) := by
  simp [Inv]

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

/-- Retirement: only the matching serial retires a loan. -/
theorem ended_stale (s : State) (i : Input) (hop : i.op = .Ended) (hd : s.phase ≠ .Done)
    (h : i.attempt ≠ s.serial) : step s i = (s, {}) := by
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

end Resident
