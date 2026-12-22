import Verified
open Resident

/-
Deterministic executable vectors from the proved `step`.
Format (all numbers decimal, u64 as two u32 limbs, high first):

  resident-vectors v1
  V <id>;<state ints>;<input ints>;<post-state ints>;<effect ints>
  ...
  end <count>

Field order is fixed and mirrored by replay/vectors_test.odin. Pure evaluation only:
no Lean runtime ABI is introduced.
-/

def limbs (n : Nat) : List Nat := [n / 4294967296, n % 4294967296]
def bn (x : Bool) : Nat := if x then 1 else 0

def stateInts (s : State) : List Nat :=
  [s.phase.ctorIdx] ++ limbs s.serial ++ limbs s.outstanding ++ limbs s.accepted ++
  limbs s.applied ++ limbs s.ended ++ limbs s.released ++
  [bn s.pendingOpen, bn s.quitting, bn s.initialized, bn s.attached, bn s.invalidateClaimed,
   bn s.clean, bn s.modelToggle, bn s.modelPrefsDirty, bn s.trayModelClosed, bn s.hostBehind,
   bn s.resyncUsed, s.quitSource.ctorIdx, s.first.ctorIdx, s.terminal.ctorIdx,
   s.request.ctorIdx] ++ limbs s.candidate ++
  [bn s.prepared, bn s.closeDue, bn s.pollDue, bn s.routeDue, bn s.releaseClaimed, bn s.returning]

def intentInts (i : Intent) : List Nat := [i.kind.ctorIdx, bn i.flag, i.mask, bn i.deferredDisplay]

def inputInts (i : Input) : List Nat :=
  [i.op.ctorIdx] ++ limbs i.attempt ++ limbs i.revision ++ [i.command.ctorIdx] ++
  intentInts i.intent ++ [i.host.ctorIdx, i.fault.ctorIdx] ++
  [bn i.consumed, bn i.committed, bn i.behind, bn i.toggle, bn i.quit, bn i.changed, bn i.ok,
   bn i.detached]

def effectInts (e : Effects) : List Nat :=
  [bn e.poll, bn e.notify, bn e.update, bn e.correct, bn e.resync, bn e.prepare, bn e.rollback,
   bn e.apply, bn e.display, bn e.retire, bn e.release, bn e.invalidate, bn e.respond,
   bn e.rejected, bn e.coalesced, bn e.canceled, bn e.toggle] ++ intentInts e.intent ++
  [e.reply.ctorIdx] ++ limbs e.serial ++ limbs e.revision ++ [e.fault.ctorIdx]

def fmt (xs : List Nat) : String := " ".intercalate (xs.map toString)

def line (id : String) (s : State) (i : Input) (s' : State) (e : Effects) : String :=
  s!"V {id};{fmt (stateInts s)};{fmt (inputInts i)};{fmt (stateInts s')};{fmt (effectInts e)}"

-- Idle identifies the current attempt even after the window has retired.
def idleAt (k : Nat) : Input := { op := .Idle, attempt := k }

def inp (op : Op) : Input := { op := op }

def allOps : List Op :=
  [.Init, .Attach, .Idle, .Live, .Draining, .Ended, .Pump, .Hook, .Poll, .Source, .Offer,
   .Update, .Decide, .Prepared, .Correct, .Resync, .Applied, .Reply, .Released, .Fail, .Return,
   .Invalidated]

def allKinds : List Kind :=
  [.None, .OpenDashboard, .Refresh, .OpenSettings, .ClearRefreshOverride,
   .SetLaunchAtLogin, .SetShowCost, .SetBudgetDisplay, .SetPieMask, .SetRatioMask, .Quit]

/-- Scripted lifecycles. Each element is the next input; the run starts at `s0`. -/
def runScript (s0 : State) (xs : List Input) : List (State × Input × State × Effects) :=
  let rec go (s : State) : List Input → List (State × Input × State × Effects)
    | [] => []
    | i :: rest =>
        let (s', e) := step s i
        (s, i, s', e) :: go s' rest
  go s0 xs

def openInput : Intent := { kind := .OpenDashboard }
def pollOk (it : Intent) : Input :=
  { op := .Poll, host := .Ok, consumed := true, committed := true, intent := it }

def startup : List Input :=
  [{ op := .Init, ok := true }, { op := .Attach, ok := true },
   { op := .Offer, revision := 1, ok := true },
   { op := .Update, committed := true, toggle := false }]

/-- One accepted open turn from Idle with serial k. Ends with the attempt Issued. -/
def openTurn (k : Nat) : List Input :=
  [idleAt k, { op := .Pump, ok := true }, pollOk openInput,
   { op := .Source, command := .Open, attempt := k }, inp .Decide,
   { op := .Prepared, ok := true }, { op := .Correct, committed := true, toggle := true },
   inp .Reply]

def liveTurn (k : Nat) : List Input :=
  [{ op := .Live, attempt := k }, { op := .Pump, ok := true },
   { op := .Hook, attempt := k, changed := true }, { op := .Source, command := .Wait },
   inp .Decide, inp .Reply]

def closeTurn (k : Nat) : List Input :=
  [{ op := .Live, attempt := k }, { op := .Pump, ok := true },
   { op := .Source, command := .Close, attempt := k }, inp .Decide, inp .Reply,
   { op := .Draining, attempt := k }, { op := .Pump, ok := true },
   { op := .Ended, attempt := k }, { op := .Correct, committed := true, toggle := false },
   idleAt k, { op := .Released, attempt := k }]

def seqLifecycle : List Input :=
  startup ++ openTurn 0 ++ liveTurn 1 ++ closeTurn 1 ++
  [idleAt 1, { op := .Pump, ok := true },
   { op := .Offer, revision := 2, ok := true }, { op := .Offer, revision := 2, ok := true },
   { op := .Update, committed := true, toggle := false }] ++
  openTurn 1 ++ liveTurn 2 ++
  [{ op := .Live, attempt := 2 }, { op := .Source, command := .Quit }, inp .Decide, inp .Reply,
   { op := .Ended, attempt := 2 }, { op := .Return, ok := true },
   { op := .Released, attempt := 2 },
   { op := .Invalidated, ok := true, detached := true }]

def seqFailRecover : List Input :=
  startup ++
  [inp .Idle, { op := .Source, command := .Open, attempt := 0 }, inp .Decide,
   { op := .Prepared, ok := false }, inp .Reply,
   inp .Idle, { op := .Source, command := .Open, attempt := 0 }, inp .Decide,
   { op := .Prepared, ok := true }, { op := .Correct, committed := true, toggle := true },
   inp .Reply,
   { op := .Ended, attempt := 1, fault := .Attempt },
   { op := .Correct, committed := true, toggle := false },
   idleAt 1, { op := .Released, attempt := 1 },
   idleAt 1, { op := .Source, command := .Open, attempt := 1 }, inp .Decide,
   { op := .Prepared, ok := true }, { op := .Correct, committed := true, toggle := true },
   inp .Reply, { op := .Live, attempt := 2 }, { op := .Ended, attempt := 2 },
   { op := .Return, ok := true }, idleAt 2, { op := .Released, attempt := 2 },
   { op := .Invalidated, ok := false, detached := false }]

def seqBehind : List Input :=
  startup ++
  [inp .Idle, { op := .Pump, ok := true },
   { op := .Poll, host := .ReplaceFailed, consumed := true, committed := true, behind := true,
     intent := { kind := .SetShowCost, flag := true } },
   { op := .Offer, revision := 2, ok := true },
   { op := .Update, committed := true, behind := true, toggle := false },
   inp .Decide, { op := .Correct, committed := true, behind := true, toggle := false },
   { op := .Resync, ok := true, behind := false }, inp .Reply]

def seqDrainQuit : List Input :=
  startup ++ openTurn 0 ++
  [{ op := .Live, attempt := 1 }, { op := .Source, command := .Close, attempt := 1 },
   inp .Decide, inp .Reply, { op := .Draining, attempt := 1 }, { op := .Pump, ok := true },
   { op := .Source, command := .Open, attempt := 1 }, inp .Decide,
   { op := .Source, command := .Open, attempt := 1 }, inp .Decide,
   { op := .Source, command := .Close, attempt := 1 }, inp .Decide,
   { op := .Source, command := .Open, attempt := 1 }, inp .Decide,
   { op := .Source, command := .Quit }, inp .Decide, inp .Reply,
   { op := .Ended, attempt := 1 }, { op := .Return, ok := true },
   { op := .Released, attempt := 1 }, { op := .Invalidated, ok := true, detached := true }]

def seqStaleAndFaults : List Input :=
  startup ++ openTurn 0 ++
  [{ op := .Live, attempt := 1 }, { op := .Hook, attempt := 2, changed := true },
   { op := .Hook, attempt := 1, fault := .Attempt, changed := true },
   { op := .Source, command := .Open, attempt := 1 }, inp .Decide, inp .Reply,
   { op := .Live, attempt := 1 }, { op := .Ended, attempt := 2 },
   { op := .Ended, attempt := 1 }, { op := .Ended, attempt := 1 },
   { op := .Released, attempt := 1 }, idleAt 1, { op := .Released, attempt := 1 },
   { op := .Released, attempt := 1 }, { op := .Fail, fault := .Terminal },
   { op := .Return, ok := false, fault := .Terminal }]

def seqApply : List Input :=
  startup ++ openTurn 0 ++
  [{ op := .Live, attempt := 1 }, { op := .Offer, revision := 2, ok := true },
   { op := .Update, committed := true, toggle := true }, inp .Decide,
   { op := .Applied, ok := true, changed := true }, inp .Decide,
   { op := .Offer, revision := 3, ok := true },
   { op := .Update, committed := true, toggle := true }, inp .Decide,
   { op := .Applied, ok := false }, inp .Reply]

/-- Quit dominance: Decide after Quit with an unapplied live revision (and, in the second
script, an unapplied revision during a delayed drain with a queued reopen) must emit neither
apply, correction nor prepare. Mirrors the Quint `quitSuppressesApplyTest`. -/
def seqQuitDecide : List Input :=
  startup ++ openTurn 0 ++
  [{ op := .Live, attempt := 1 }, { op := .Offer, revision := 2, ok := true },
   { op := .Update, committed := true, toggle := true },
   { op := .Source, command := .Quit }, inp .Decide, inp .Decide, inp .Reply]

def seqQuitPendingDecide : List Input :=
  startup ++ openTurn 0 ++
  [{ op := .Live, attempt := 1 }, { op := .Source, command := .Close, attempt := 1 },
   inp .Decide, inp .Reply, { op := .Draining, attempt := 1 },
   { op := .Source, command := .Open, attempt := 1 }, inp .Decide,
   { op := .Offer, revision := 2, ok := true },
   { op := .Update, committed := true, toggle := true },
   { op := .Source, command := .Quit }, inp .Decide, inp .Decide]

def seqPumpFail : List Input :=
  startup ++ [inp .Idle, { op := .Pump, ok := false, fault := .Terminal }, inp .Reply,
   { op := .Return, ok := true }, { op := .Invalidated, ok := true, detached := true }]

def seqIntents : List Input :=
  startup ++ (allKinds.map fun k =>
    [inp .Idle, { op := .Pump, ok := true }, pollOk { kind := k, flag := true, mask := 4294967295 },
     inp .Decide]).flatten ++
  (allKinds.map fun k =>
    [inp .Idle, { op := .Pump, ok := true },
     pollOk { kind := k, flag := true, mask := 4294967295, deferredDisplay := true },
     inp .Decide]).flatten

/-- Reviewed near-limit cut (B = M - 2): initialized, attached, Idle, fully released. -/
def nearState : State :=
  { initialized := true, attached := true, serial := M - 2, ended := M - 2, released := M - 2,
    accepted := M - 2, pollDue := false }

def seqNear : List Input :=
  [{ op := .Offer, revision := M - 1, ok := true },
   { op := .Update, committed := true, toggle := false },
   { op := .Offer, revision := M, ok := true },
   { op := .Update, committed := true, toggle := false },
   { op := .Offer, revision := M, ok := true }] ++
  openTurn (M - 2) ++ [{ op := .Live, attempt := M - 1 }, { op := .Ended, attempt := M - 1 },
   idleAt (M - 1), { op := .Released, attempt := M - 1 }] ++
  openTurn (M - 1) ++ [{ op := .Live, attempt := M }, { op := .Ended, attempt := M },
   idleAt M, { op := .Released, attempt := M }] ++
  [idleAt M, { op := .Source, command := .Open, attempt := M }, inp .Decide, inp .Reply,
   { op := .Return, ok := true }, { op := .Invalidated, ok := true, detached := true }]

def flagSets : List Input :=
  [{}, { ok := true }, { ok := true, committed := true },
   { ok := true, committed := true, behind := true, toggle := true, changed := true },
   { quit := true, changed := true }, { committed := true, behind := true, detached := true }]

def probesFor (s : State) : List Input := Id.run do
  let mut out : List Input := []
  for op in allOps do
    for a in [s.serial, if s.serial == M then M - 1 else s.serial + 1] do
      for f in flagSets do
        for ft in [Fault.None, Fault.Attempt] do
          out := out ++ [{ f with op := op, attempt := a, fault := ft }]
  for k in allKinds do
    for h in [HostResult.Ok, .ReplaceFailed, .Drop, .Lost] do
      out := out ++ [{ op := .Poll, host := h, consumed := true, committed := true,
                       intent := { kind := k, flag := true, mask := 1 } },
                     { op := .Poll, host := h, consumed := true, committed := true,
                       intent := { kind := k, flag := true, mask := 1, deferredDisplay := true } }]
  for c in [Action.Wait, .Open, .Close, .Quit] do
    for a in [s.serial, if s.serial == M then M - 1 else s.serial + 1] do
      out := out ++ [{ op := .Source, command := c, attempt := a }]
  for r in [0, s.accepted, if s.accepted == M then M - 1 else s.accepted + 1, M] do
    for ok in [false, true] do
      out := out ++ [{ op := .Offer, revision := r, ok := ok }]
  return out

def scripts : List (String × State × List Input) :=
  [("lifecycle", {}, seqLifecycle), ("failrecover", {}, seqFailRecover),
   ("behind", {}, seqBehind), ("drainquit", {}, seqDrainQuit),
   ("stale", {}, seqStaleAndFaults), ("apply", {}, seqApply), ("quitdecide", {}, seqQuitDecide),
   ("quitpending", {}, seqQuitPendingDecide), ("pumpfail", {}, seqPumpFail),
   ("intents", {}, seqIntents), ("near", nearState, seqNear)]

def main : IO Unit := do
  -- Require this directed path itself to reach exhaustion, independently
  -- of the exhaustive one-step probes over previously seen states.
  let limit := runL nearState seqNear
  unless limit.serial == M && limit.released == M && limit.terminal == .Exhausted do
    throw (IO.userError "near-limit script failed to release the last attempt and exhaust")
  IO.println "resident-vectors v1"
  let mut count := 0
  let mut seen : List State := []
  for (name, s0, xs) in scripts do
    let mut j := 0
    for (s, i, s', e) in runScript s0 xs do
      IO.println (line s!"{name}.{j}" s i s' e)
      count := count + 1
      j := j + 1
      if !(seen.contains s) then
        seen := seen ++ [s]
  let mut k := 0
  for s in seen do
    let mut j := 0
    for i in probesFor s do
      let (s', e) := step s i
      IO.println (line s!"probe{k}.{j}" s i s' e)
      count := count + 1
      j := j + 1
    k := k + 1
  IO.println s!"end {count}"
