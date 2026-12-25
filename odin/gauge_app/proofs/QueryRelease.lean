import Std

namespace QueryRelease

-- Scalars copied from the worker pass. Mirrors query_release in query.odin.
structure Ev where
  scanned : Bool
  viewed : Bool
  hasTotals : Bool
  exact : Bool
  unpriced : Nat
  activeEvents : Nat
  activeHasCost : Bool
  selHasCost : Bool
  selTokens : Nat

def release (workerOk : Bool) (e : Ev) : Bool :=
  workerOk && e.scanned && e.viewed && e.hasTotals && e.exact && e.unpriced == 0 &&
    (e.activeEvents == 0 || e.activeHasCost) && (e.selHasCost || e.selTokens == 0)

-- Released totals imply every required condition.
theorem release_implies (w : Bool) (e : Ev) (h : release w e = true) :
    w = true ∧ e.scanned = true ∧ e.viewed = true ∧ e.hasTotals = true ∧
      e.exact = true ∧ e.unpriced = 0 := by
  unfold release at h
  simp only [Bool.and_eq_true, Bool.or_eq_true, beq_iff_eq] at h
  obtain ⟨⟨⟨⟨⟨⟨⟨hw, hs⟩, hv⟩, ht⟩, hx⟩, hu⟩, _⟩, _⟩ := h
  exact ⟨hw, hs, hv, ht, hx, hu⟩

-- Unpriced usage and inexact quality are failures; success and partial are disjoint.
theorem unpriced_blocks (w : Bool) (e : Ev) (h : e.unpriced ≠ 0) : release w e = false := by
  cases hr : release w e
  · rfl
  · exact absurd (release_implies w e hr).2.2.2.2.2 h

theorem inexact_blocks (w : Bool) (e : Ev) (h : e.exact = false) : release w e = false := by
  cases hr : release w e
  · rfl
  · have := (release_implies w e hr).2.2.2.2.1
    rw [h] at this
    exact absurd this (by decide)

theorem disjoint (w : Bool) (e : Ev) : (release w e && !release w e) = false := by
  cases release w e <;> rfl

-- Intervals overlap: the unpriced count is a maximum and never exceeds a sum.
theorem overlap_bound (a b : Nat) : max a b ≤ a + b := by omega

-- Resident dashboard token-quality gate (mirrors token_quality_acceptable in worker.odin).
-- Allows .partial when only Reason_Oversized (bit 5 = 32) / Reason_Discarding (bit 8 = 256)
-- are present, while blocking Stale(0), MissingInput(1), NotAdmitted(2),
-- IncompleteCoverage(3), Malformed(4), MissingContext(6), and Pending(7).
inductive TokenQuality where
  | exact
  | partialQ
  | unavailable
  deriving DecidableEq

def reasonOversized : Nat := 1 <<< 5
def reasonDiscarding : Nat := 1 <<< 8
def nonOversizedDefects : Nat :=
  (1 <<< 0) ||| (1 <<< 1) ||| (1 <<< 2) ||| (1 <<< 3) |||
  (1 <<< 4) ||| (1 <<< 6) ||| (1 <<< 7)

def tokenQualityAcceptable (tq : TokenQuality) (reasons : Nat) : Bool :=
  match tq with
  | .exact => true
  | .partialQ => (reasons &&& nonOversizedDefects) == 0
  | .unavailable => false

theorem exact_always_acceptable (r : Nat) : tokenQualityAcceptable .exact r = true := rfl

theorem unavailable_never_acceptable (r : Nat) : tokenQualityAcceptable .unavailable r = false := rfl

theorem oversized_only_acceptable :
    tokenQualityAcceptable .partialQ (reasonOversized ||| reasonDiscarding) = true := by decide

theorem malformed_bit_blocks (r : Nat) (h : (r &&& (1 <<< 4)) ≠ 0) :
    tokenQualityAcceptable .partialQ r = false := by
  unfold tokenQualityAcceptable
  simp only [beq_eq_false_iff_ne]
  intro hzero
  apply h
  have h1 : (r &&& nonOversizedDefects) &&& (1 <<< 4) = 0 := by rw [hzero]; rfl
  have h2 : (r &&& nonOversizedDefects) &&& (1 <<< 4) = r &&& (nonOversizedDefects &&& (1 <<< 4)) := by
    exact Nat.and_assoc r nonOversizedDefects (1 <<< 4)
  have h3 : nonOversizedDefects &&& (1 <<< 4) = 1 <<< 4 := by decide
  rw [h2, h3] at h1
  exact h1

theorem pending_bit_blocks (r : Nat) (h : (r &&& (1 <<< 7)) ≠ 0) :
    tokenQualityAcceptable .partialQ r = false := by
  unfold tokenQualityAcceptable
  simp only [beq_eq_false_iff_ne]
  intro hzero
  apply h
  have h1 : (r &&& nonOversizedDefects) &&& (1 <<< 7) = 0 := by rw [hzero]; rfl
  have h2 : (r &&& nonOversizedDefects) &&& (1 <<< 7) = r &&& (nonOversizedDefects &&& (1 <<< 7)) := by
    exact Nat.and_assoc r nonOversizedDefects (1 <<< 7)
  have h3 : nonOversizedDefects &&& (1 <<< 7) = 1 <<< 7 := by decide
  rw [h2, h3] at h1
  exact h1

-- Period navigation async race, explicit Cancel, stale Err, & Yesterday instant projection
-- (mirrors `fill_ready`, `execute_effects`, and `app_next` in `odin/gauge_app/app/main.odin`).

inductive ResOutcome where
  | ok | err | canceled
  deriving DecidableEq

/-- Effective history lag projected by `fill_ready`: a current (`projHistory = 0`)
    30-day projection covers `[today - 29, today]`, which contains Yesterday
    (`today - 1`) in slot 29 for immediate single-day preview while the full
    `history_days = 1` rescan runs in the background. -/
def effectiveHistory (reqHistory projHistory : Nat) : Nat :=
  if reqHistory == 1 && projHistory == 0 then 1 else projHistory

/-- Mirrors `stale_period` in `app_next`: both `.ok` and `.err` completions whose
    dispatched `jobHistory` does not match the current `reqHistory` are stale
    unconditionally (regardless of whether `pending` is set). -/
def isStalePeriod (outcome : ResOutcome) (reqHistory jobHistory : Nat) : Bool :=
  (outcome == .ok || outcome == .err) && (jobHistory != reqHistory)

/-- Mirrors the post-`Complete` redispatch rule in `app_next`: an explicit user
    cancel (`userCanceled = true`) never triggers automatic redispatch; otherwise
    a stale completion or internal `.canceled` with mismatched held projection
    redispatches when idle and alive. -/
def needPeriodSync (userCanceled outcomeCanceled hasProj : Bool)
    (lastProjHistory reqHistory : Nat) : Bool :=
  !userCanceled && outcomeCanceled && (!hasProj || lastProjHistory != reqHistory)

def shouldRedispatchAfterStale (userCanceled stale needSync busy stopping quitting : Bool) : Bool :=
  !userCanceled && (stale || needSync) && !busy && !stopping && !quitting

/-- Instant Yesterday projection from a `history_days = 0` snapshot yields `1`. -/
theorem effective_history_yesterday_instant :
    effectiveHistory 1 0 = 1 := by
  rfl

/-- Yesterday (`today - 1`) is always inside the 30-day `[today - 29, today]`
    window of a `history_days = 0` projection (for any ordinal `today ≥ 29`). -/
theorem yesterday_single_day_in_zero_window (today : Nat) (h : 29 ≤ today) :
    today - 29 ≤ today - 1 ∧ today - 1 ≤ today := by
  omega

/-- Current Today projection from a `history_days = 0` snapshot stays `0`. -/
theorem effective_history_today_stays_zero :
    effectiveHistory 0 0 = 0 := by
  rfl

/-- Any matching projection preserves its `history_days`. -/
theorem effective_history_matching (h : Nat) :
    effectiveHistory h h = h := by
  unfold effectiveHistory
  cases h <;> simp

/-- Any `.ok` completion with mismatched `jobHistory ≠ reqHistory` is stale. -/
theorem stale_ok_blocks_mismatch (req job : Nat) (h : job ≠ req) :
    isStalePeriod .ok req job = true := by
  unfold isStalePeriod
  simp [h]

/-- Any `.err` completion with mismatched `jobHistory ≠ reqHistory` is also stale
    and cannot overwrite the current display with `.Error`. -/
theorem stale_err_blocks_overwrite (req job : Nat) (h : job ≠ req) :
    isStalePeriod .err req job = true := by
  unfold isStalePeriod
  simp [h]

/-- Matching `.ok` or `.err` completions are never classified as stale. -/
theorem matching_period_not_stale (outcome : ResOutcome) (h : Nat) :
    isStalePeriod outcome h h = false := by
  unfold isStalePeriod
  cases outcome <;> simp

/-- Explicit user Cancel Refresh NEVER triggers automatic redispatch. -/
theorem user_cancel_never_redispatches (stale needSync busy stopping quitting : Bool) :
    shouldRedispatchAfterStale true stale needSync busy stopping quitting = false := by
  rfl

/-- A stale completion when not user-canceled, idle, and alive always triggers
    a redispatch so the UI never stalls on an outdated period. -/
theorem stale_when_idle_redispatches (req job : Nat) (needSync : Bool) (h : job ≠ req) :
    shouldRedispatchAfterStale false (isStalePeriod .ok req job) needSync false false false = true := by
  unfold shouldRedispatchAfterStale
  rw [stale_ok_blocks_mismatch req job h]
  rfl

/-- An internal `.canceled` completion when idle and alive whose held projection
    does not match `reqHistory` always triggers a redispatch. -/
theorem canceled_mismatch_redispatches (stale : Bool) (lastProj req : Nat) (h : lastProj ≠ req) :
    shouldRedispatchAfterStale false stale (needPeriodSync false true true lastProj req) false false false = true := by
  unfold shouldRedispatchAfterStale needPeriodSync
  simp [h]

/-- While stopping or quitting, stale completions never redispatch. -/
theorem stale_never_redispatches_when_stopping (userCanceled stale needSync busy quitting : Bool) :
    shouldRedispatchAfterStale userCanceled stale needSync busy true quitting = false := by
  unfold shouldRedispatchAfterStale
  simp

end QueryRelease
