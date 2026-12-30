# Gauge across dashboard sessions

Revised after design-review.md, 2026-12-16. The workflow log was absent on retry. This is a design-only revision. Verification below is planned, with the dependency failure attributed to the prior review.

## Contract and boundaries

Closing the dashboard must leave one responsive Gauge item with an accurate Open command. A later open presents the most recent accepted usage data. At every callback boundary at most one attempt owns borrowed hook data. Only its matching Ended can retire it. Quit cancels every future open and leaves the item installed until the driver returns. Successful shutdown requires positive evidence of release.

The reference in `.raven/port-reference/crates/ai-usage-app/src/tray_runtime.rs` samples child-manager visibility when building the tray view, deduplicates projections and owns the refresh loop. Preserve the visibility feedback and refresh independence. Here one in-process resident driver replaces dashboard child management. The caller supplies data and owns external effects. No collector, credentials, settings store, startup registration, IPC or second event loop.

| Planned path under odin/resident_app | Responsibility and imports |
|---|---|
| policy/transition.odin, policy/route.odin | Allocation-free production state, input, effects, step and routing. No imports. Translate validated host reports to scalar facts in tray.odin. Policy, vectors and replay remain independent of tray_host/portable, tray_model and usage_windows. |
| app.odin, tray.odin | Darwin public entry, private scope and effect executor. Import policy, tray_host, tray_model and gekko:status_item. Only tray_host owns the installation and model. |
| dashboard.odin | Private attempt, hooks and scene input mapping. Import dashboard_scene and its state, dashboard_paint, Gekko window and scene_paint. Resolve all Gekko imports to the same vendor/gekko tree. |
| consumer/main.odin | Ordinary separately built executable importing the public app and input types. Run until quit with an explicitly labeled sample or unavailable data. Print unhandled requests with their values. No provider claims or test switches. |
| proofs/Verified.lean, proofs/Eval.lean, model/resident.qnt, replay/, check.py | Verification only. Replay imports production policy. Keep native tests alongside the private executor and external API tests in an importing test package. Every test-only Odin file including replay, helpers and smoke starts with `#+test`. |

Use package-private declarations for all implementation details. No dependency edits, native bindings, backend override, direct status graph access, homemade drawing, or application policy in Gekko. The existing dashboard_paint consumer demonstrates attach and cleanup, but its capture path cannot establish presentation.

**Coordinator capability report.** Integration is blocked. The pinned Odin dev-2026-12-nightly:709b1cf review runs exited 1 for checks of odin/tray_host and odin/tray_host/portable and the tray_host consumer build. Confirmed in source, odin/tray_host/portable/portable_test.odin lacks `#+test` and lines 410 and 417 access `tm.CHARTS`, private at odin/tray_model/project.odin:157–158. The diagnostic is `Error: 'CHARTS' is not exported by 'tm'`. The same import prevents building resident_app and its consumer. Coordinator action is to tag the dependency test and use public chart data in it, then verify test and production builds upstream. No local shim, exclusion or dependency edit.

The public status_item API supports begin_accessory, pump_once and item operations. It exposes neither a menu-selection injector nor an accessory end operation. tray_host exposes poll_one and no synthetic event enqueue. window offers request_close and completed GPU counts, without a public red-button simulator or compositor visibility receipt. Automated commands, native menu selection, native close and completed rendering must be reported separately. A requirement for automated native clicks, red-button delivery or physical visibility needs additional reviewed support or separately observed manual evidence. No such claim follows from this smoke.

## Proposed public API

Odin signatures and field groups below specify the planned interface. `tm`, `ds`, `th`, `win`, `gp`, `si` denote the existing packages above.

```odin
Content :: enum u8 {Loading, Ready, Error}
Phase :: policy.Phase
Quit_Source :: policy.Quit_Source
Origin :: enum u8 {Internal, Native_Host, Source, Driver, Hook}
Stage :: enum u8 {
    None, Guard, Allocate, Init, Validate, Update, Launch, Attach, Pump, Poll,
    Action, Correct, Resync, Prepare, Issue, Bind, Resize, Input, Apply, Draw,
    Close, Ended, Release, Return, Invalidate, Protocol,
}
Disposition :: enum u8 {Observed, Accepted, Rejected, Coalesced, Queued, Canceled, Failed}
Severity :: enum u8 {Clean, Recovered, Fatal, Incomplete}
Error :: enum u8 {
    None, Reentry, Config, Allocation, Wrong_Thread, Invalid_Snapshot, Revision,
    Host, Accessory, Scene, Paint, Window, Exhaustion, Protocol, Cleanup,
}
Failure :: struct {
    code: Error,
    stage: Stage,
    attempt, revision: u64,
    status: si.Result,
    host: th.Report,
    scene: ds.Error,
    reject: dst.Reject,
    paint: gp.Error,
    window: win.Result,
}
View :: struct {
    phase: Phase,
    attempt, accepted_revision, applied_revision, draw_sequence: u64,
    pending_open, quitting, gpu_valid: bool,
    gpu: win.Gpu_Snapshot,
}
Event :: struct {
    view: View,
    origin: Origin,
    stage: Stage,
    disposition: Disposition,
    failure: Failure,
    has_host, has_pump, has_result: bool,
    host: th.Report,
    pump: si.Pump_Status,
    status: si.Result,
    result: win.Result,
    init_calls, accepted_inits, draw_calls, close_calls: u64,
}
Report :: struct {
    severity: Severity,
    first_error, first_terminal, cleanup_error: Failure,
    cleanup: th.Report,
    has_driver, has_ended, cleanup_attempted, cleanup_complete, counter_overflow: bool,
    driver, last_ended: win.Result,
    quit_source: Quit_Source,
    accepted_updates, rejected_updates, overflows, drops, intents, opens, ended: u64,
    failures, releases, rollbacks, attaches, detach_attempts: u64,
}
Snapshot :: struct {
    revision: u64,
    tray: tm.Input,
    content: Content,
    source: ds.Source_Input,
    reason: string,
}
Command :: enum {None, Open, Close, Quit}
Input :: struct {
    replacement: ^Snapshot,
    command: Command,
    attempt: u64,
}
Config :: struct {
    instance: u64,
    initial: ^Snapshot,
    next: proc(view: View, user: rawptr) -> Input,
    action: proc(intent: tm.Intent, user: rawptr),
    observe: proc(event: Event, user: rawptr),
    user: rawptr,
    allocator: mem.Allocator,
}
run :: proc(cfg: Config) -> Report
```

Here dst is dashboard_scene/state. Zero code means absent failure. Read only the detail matching the code and stage, with the whole host report for host failures and the by-value window result including diagnostic bytes for driver failures.

First claim a private process u32 with core:sync.atomic_compare_exchange_strong from 0 to 1. A loser returns Fatal/Reentry without callbacks or ownership. Hold through cleanup, defer atomic_store to 0 for the winner. Delegate thread checks to th.init (Wrong_Thread before model creation), si.begin_accessory (Wrong_Thread) and win.run_resident (Not_Main_Thread). Preserve the original status and stop at the first refusal. Before th.init only validate config and allocate zeroed storage. No local foreign declarations.

Require a fresh process, main thread, nonzero instance, valid allocator, initial snapshot and action sink. next and observe are optional. next returns at most one complete update and one command per ordinary turn. Callbacks are synchronous, bounded, nonblocking and nonreentrant. No recursion, pumping, retaining window pointers, work queues or concurrent mutation. The caller keeps user storage through return. Each offered snapshot and its nested strings, tables, segments, sessions, commands and providers remain immutable until the next call to next. At that call the caller may reclaim all earlier offers except the accepted revision shown in View, which remains borrowed until a later View confirms replacement or run returns. Keep the initial data alive through the first next call or return. Use distinct revisions for distinct backing storage and keep the original accepted storage on duplicate rejection. Two alternating buffers suffice. No pointer into callback locals or temporary memory may escape. Copy top-level values into scope storage. Expose accepted revision so callers can distinguish rejection. No implicit clock or refresh.

* View is a by-value observation of boundary phase, latest attempt (initially zero), accepted revision, applied scene revision, pending open, quitting, and a sampled win.Gpu_Snapshot with a validity bit only for a live session. Stamp Open and Close with the observed attempt. Quit is global. Inputs cannot carry a fabricated host report or raw action ID.
* Event adds origin (native host, source, driver, hook, internal), stage, disposition, optional copied th.Report, pump result/status, attempt and scene revision, draw sequence, callback counts, optional win.Result and typed failure detail. Emit at effect completion including failures and after retirement. Deliver observer calls outside native hooks using fixed counters and first-error slots, never retaining a borrowed frame. Preserve every Ended. No unbounded journal inside run.
* Report contains first error with stage, attempt, revision and underlying si.Result, th.Report, ds.Error, gp.Error or win.Result as applicable, first terminal error, cleanup report, driver return, last Ended, counts of accepted/rejected updates, overflows, intents, opens, Ended, failures, releases and detach attempts, quit source and cleanup_complete. Distinguish clean, recovered-with-errors and fatal/incomplete. Counters saturate with a reported overflow flag. Identity counters never saturate into reuse or wrap. No borrowed diagnostics in results.

### Snapshot admission and feedback

1. Reject zero, duplicate or decreasing revision before side effects. Larger u64 values may skip. At maximum no higher source revision is admissible. Internal toggle and preference corrections still use the retained data. Treat snapshot revision, tray instance/generation, installed lifetime/revision and resident attempt as separate domains. A hidden tray change can leave model generation unchanged.
2. Check signed lengths for negativity, upper bounds and nonzero length with nil data before indexing, slicing, multiplying or traversing each used slice/string, outer containers first. Valid readable storage remains a caller obligation. Allow up to five providers and five command reports, 4096 bytes for present tray error, 256 each for label and default_command and 2048 for present configured_path. Reject unknown content. For Ready ignore reason, require exactly 30 table.days, at most 64 offsets and 256 sessions, with at most 256 bytes each for agent, model, machine, present directory.value and present effort.value. Validate via ds.source_build(input, cfg.allocator, scratch) and ds.source_destroy on success, including while closed. Use a fresh growable scratch arena backed by cfg.allocator for each build or replace_source, released after the call and any temporary result destruction, including on failure. Loading and Error ignore source. Both reject malformed storage or reason longer than ds.MAX_REASON_BYTES (160). Pass admitted reason unchanged to ds.set_status, which substitutes DEFAULT_REASON for empty or invalid single-line text. No scene creation, layout or display while closed. The validation fold costs an extra pass on a changed Ready snapshot because replace_source accepts raw input only.
3. Form a local tm.Input with dashboard_open overridden by policy. Call th.update. A model rejection retains the old snapshot. On model_accepted commit the new revision and borrowed payload even if publication subsequently fails. Record the failure independently. No distributed atomicity claim. When still Live and staying open, apply the latest unapplied revision once to the same scene via replace_source or set_status. Advance applied revision only on success. A scene failure preserves its earlier transaction, closes the attempt and keeps the accepted data for retry. Never paint the old scene tagged with the new revision. While draining just retain the latest. A fresh attempt always starts with the latest and resets dashboard interaction defaults.
4. The desired tray toggle is true for a selected admission (including preparation) or usable session until Close, Draining, Ended or quit. A queued reopen during drain stays labeled Open until admission. Track the last model-accepted toggle including tm.activate's optimistic change. Correct differences with th.update using the retained authoritative tray fields. Reconcile at the final decision, on preparation rollback and at non-quitting Ended. Avoid redundant updates. A native close during a pump can make the entry snapshot obsolete. Correct at the next boundary even if no Draining occurred. Never update a quit-closed model.
5. Pass Refresh, OpenSettings, ClearRefreshOverride, SetLaunchAtLogin, SetShowCost, SetBudgetDisplay, SetPieMask and SetRatioMask once to action, with the original flag and mask. No persistence success is implied. Mark model_prefs_dirty on the five optimistic preference edits (ClearRefreshOverride, SetShowCost, SetBudgetDisplay, SetPieMask, SetRatioMask). Restore authority once after next, using the newest accepted snapshot. Refresh, OpenSettings and SetLaunchAtLogin have zero delta. This prevents later toggle reconciliation from accidentally committing preferences. None has no effect.

## Transitions and lifetime

Use one production `policy.step(State, Input) -> (State, Effects)` for the ordered substeps below. Inputs include actual host observations, boundary and command stamps, preparation results, hook facts, quit/error and cleanup results. Output explicit decisions to poll, notify, correct, prepare, issue a request, update a scene, request display, retire, invalidate or report failure. Execute each authorized effect once and feed back its real outcome. Separate pure policy names from app API names. Do not reimplement decisions in replay or the native executor.

The following is the scalar contract in policy. Initial state and unused input/output fields are zero. Retired means matching Ended was consumed and storage remains pinned through callback return.

```odin
Phase :: enum u8 {Idle, Preparing, Issued, Live, Closing, Draining, Retired, Returned, Done}
Quit_Source :: enum u8 {None, Tray, Source, Hook, Fatal}
Action :: enum u8 {Wait, Open, Close, Quit}
Kind :: enum u8 {
    None, OpenDashboard, CloseDashboard, Refresh, OpenSettings, ClearRefreshOverride,
    SetLaunchAtLogin, SetShowCost, SetBudgetDisplay, SetPieMask, SetRatioMask, Quit,
}
Intent :: struct {kind: Kind, flag: bool, mask: u32}
Fault :: enum u8 {None, Input, Publish, Attempt, Exhausted, Protocol, Terminal, Cleanup}
Host_Result :: enum u8 {Ok, Drop, Invalid_Input, Replace_Failed, Lost, Fatal}
Op :: enum u8 {
    Init, Attach, Idle, Live, Draining, Ended, Pump, Hook, Poll, Source,
    Offer, Update, Decide, Prepared, Correct, Resync, Applied, Reply,
    Released, Fail, Return, Invalidated,
}
State :: struct {
    phase: Phase,
    serial, outstanding, accepted, applied, ended, released: u64,
    pending_open, quitting, initialized, attached, invalidate_claimed, clean: bool,
    model_toggle, model_prefs_dirty, tray_model_closed, host_behind, resync_used: bool,
    quit_source: Quit_Source,
    first, terminal: Fault,
    request: Action,
    candidate: u64,
    prepared, close_due, poll_due, route_due, release_claimed, returning: bool,
}
Input :: struct {
    op: Op,
    attempt, revision: u64,
    command: Action,
    intent: Intent,
    host: Host_Result,
    fault: Fault,
    consumed, committed, behind, toggle, quit, changed, ok, detached: bool,
}
Effects :: struct {
    poll, notify, update, correct, resync, prepare, rollback, apply, display: bool,
    retire, release, invalidate, respond, rejected, coalesced, canceled, toggle: bool,
    intent: Intent,
    reply: Action,
    serial, revision: u64,
    fault: Fault,
}
step :: proc(s: State, i: Input) -> (State, Effects)
```

Map enums by exhaustive name in the adapter. Use th.Report.event_consumed, model_accepted, intent and snapshot_valid with phase Behind. Map Empty, Stale_Handle, Stale_Revision, Foreign_Instance, Stale_Generation, Unknown and Disabled to Drop. Only source Update Model_Error with InvalidInput/CapacityExceeded is Invalid_Input. Native_Error at Replace with a valid Behind snapshot is Replace_Failed. Lost_Ownership maps to Lost and revokes attached. All other unexpected outcomes are fatal. Carry the submitted toggle for Update/Correct. Preserve original details in the executor. Store only the first nonzero scalar fault in first and the first fatal one in terminal.

* Init and Attach record real success. Initial Offer/Update runs between them with toggle false and any rejection terminal. Idle after release, Live and Draining begin a turn, clear request, close_due and resync_used and arm poll_due once. Hook consumes matching mailbox facts. Pump success spends poll_due and emits poll with route_due set only when routable. Poll consumes route_due even on Empty.
* Source merges commands into request. Offer checks the new revision and validation result before setting candidate and emitting update. Update consumes that candidate, committing only on model acceptance. Decide consumes request and chooses preparation, close or live application. Prepared and Applied record outcomes. On successful preparation set applied to accepted, reset applied on rollback and release, and increment serial only at Open reply. A successful live Applied advances applied and emits display only for changed content. Treat each successful replace_source or set_status for a new revision as a publication, since these return only an error. Decide (when no attempt work is required), Prepared, Applied and Ended emit correct or resync under the reconciliation rules below. Correct and Resync consume publication results. Correct may emit resync. Effects carry the requested toggle explicitly. Reply alone authorizes the final driver response, including admission of a prepared loan.
* Ended records retirement. Subsequent Idle or Return claims release from Retired, with Released acknowledging destruction before any other work. On the Idle path reapply the saved Idle input once after Released to arm that turn. Guard release with release_claimed and set returning on Return. Released requires Retired, matching serial and a claim, clears the claim and applied revision, then awaits the saved Idle boundary or enters Returned before issuing invalidate. Claim invalidate once for initialized hosts, even after attach failure. Invalidated records cleanup and enters Done. Fail carries a classified fault, including startup rollback via Return. No claim is needed for uninitialized storage.

For Invalidated, ok requires cleanup_complete, Zero and no installation. detached records an actual successful detach, required if still attached at invalidation. Use effect serial/revision for the target loan/data and respond to distinguish Wait from no reply. Enforce lifecycle guards in step, with single outstanding executor operations completed synchronously before the next independent observation. Model this call discipline as an environment assumption, including no fabricated completion, matched release acknowledgment and one Source per ordinary turn. Stale logical stamps never trigger an effect on another loan. Test illegal inputs separately. App counters other than issued (serial), ended and released, native diagnostics and GPU samples stay outside the scalar model.

| Observation | Decision |
|---|---|
| Startup | Allocate aligned zeroed th.Host on the heap. th.init and initial detached update precede si.begin_accessory. On success attach once with th.attach then enter win.run_resident exactly once. No retry of singleton creation. Unwind only claimed resources on any prefix failure. |
| Idle(k) | Require no outstanding loan and the last serial k. One pending or fresh Open permits one preparation. Coalesce duplicates. Close cancels pending work. At max(u64) reject Open with exhaustion and quit before allocation. |
| Preparation success | Recheck quit and cancellation, synchronize the toggle, then issue Open with nil backend and serial k+1. Reserve stable hook data before returning. No advance on a local failure. Roll back unissued preparation in reverse order and consume that request. Retry requires a fresh Open. |
| Issued(k) | Startup callbacks may precede any Live notification. Accept matching Live, Draining or Ended directly. Never assume init or front succeeded. |
| Live(k) | Repeated Open is satisfied without preparing or resetting. Close returns Close once and enters Closing. Wait keeps the session. Driver stop during the pump takes precedence over a stale Live request. |
| Closing or Draining(k) | No new session, draw request or scene update. Continue pumping, polling and accepting data. Coalesce a new Open into one pending bit. Close clears it. Never infer retirement from time, a close callback or zero GPU counters. |
| Ended(k) | Require exactly the outstanding serial. Copy result, classify it, revoke window access, mark Retired, reconcile closed state only if still running and answer Wait or Quit only. Never return Open here. Keep all attempt storage through this callback. Release at the next Idle entry or after driver return before preparing again. A pending reopen survives to that Idle unless canceled. |
| Quit anywhere | Clear pending, suppress future opens, source work and redraws. Return Quit, including during drain. Gekko may sleep through further drain without calling turn and still deliver final Ended. Process it even when quitting. Do not require a final Idle. |
| Return | Check the driver result and outstanding claims. Finish retired cleanup, invalidate the tray host once, report disposition and release safe storage. Done absorbs all subsequent inputs. |

Ignore stale, future, duplicate and wrong-phase logical feedback without releasing anything. Unexpected impossible driver feedback is a protocol fault and requests terminal shutdown without fabricating Ended. A pending intent accepted during drain belongs to that draining serial and is deliberately promoted only on its own retirement. A copied old command cannot authorize a different serial. Within one serial repeated requests are coalesced, with no finer command identity. Never dereference an expired pointer to test a serial.

### Bounded turn order

1. Process retirement and validate the driver boundary. Flush any earlier startup, draw and close mailbox records before classifying Ended or acting on an already latched stop. Ended does no pump, poll or next. It can reconcile the closed toggle once if continuing. Quit skips all remaining ordinary work, including **every** th.update and th.resync through final Ended, irrespective of quit origin. Still consume Ended and invalidate on return.
2. On ordinary Idle, Live and Draining call si.pump_once(16) exactly once. No nested pump, sleep loop or retry until empty. The timeout bounds waiting only. Drain hook facts even on pump failure, for Idle and Dispatched alike. Apply matching Hook steps and emit hook observe events before reporting the pump result. Use fixed per-attempt counters, one first-error slot and sticky quit/stop bits, coalescing repeated draw observations to the latest sequence. Preserve first-fault order. A local hook error in Live immediately changes policy to Closing, sets desired toggle false and forbids live updates and display. Hook quit wins even with a simultaneous fault. Process pump failure as terminal. Sample win.gpu_snapshot after hook delivery only on a still usable matching Live window. Reset validity elsewhere. Keep draw_sequence local to that attempt.
3. Pump success authorizes at most one th.poll_one while attached and routable. No separate si.poll. Only a consumed, committed Poll with non-None intent routes. Delegate slot, lifetime, installed revision, instance, generation, enabled row and action checks to the host. Never compare to post-activation generation or parse labels. Count rejected rows separately from Empty and count observed overflow on all calls. A committed action survives publication failure. Notify once before escalating the failure. Dashboard intents set model_toggle to their optimistic target and merge a command for this boundary. Tray Quit sets tray_model_closed and quitting immediately. Keep a publication failure pending through command selection if recoverable. A fatal failure cancels admission.
4. Unless quitting, call next(view,user) once after poll and action, with the post-hook phase, draw sequence and sampled GPU facts. Validate Open/Close against current serial, including zero at startup. Quit is global and suppresses even a simultaneous replacement. Otherwise merge Quit > Close > Open > Wait. In Closing or Draining a same-turn Open queues, Close cancels. A native stop invisible to the adapter during pump can supersede a Live reply inside Gekko. Use the next driver boundary to correct visibility. A stop without a delivered hook fact can therefore coalesce a same-turn Open against the previous Live observation.
5. Compute the intended toggle from the merged command and phase (true for prospective Idle admission or continuing Live only). Submit at most one valid source replacement with that override before preparing or applying. On model acceptance update model_toggle and clear model_prefs_dirty even if publication failed. On rejection retain old authority and dirty state. Decide, perform at most one preparation or live application, then reconcile the actual target. One final th.update on retained data suffices if dirty or toggle differs. A successful confirming replacement needs no second update. A failed preparation or live application forces false before this correction. If a prepared request is abandoned after correction, unwind once and allow one rollback correction only while continuing. Never correct a quit-closed model.
6. Authoritative update always precedes resync. A Behind poll after an optimistic preference or queued dashboard click must first get the replacement or correction above. Refresh host_behind from each valid report. If still Behind after all required updates (possibly zero), allow exactly one th.resync for the turn on the now authoritative state. Require Synced before Reply can admit Open. A rejected required correction, persistent Behind, or further need for resync is terminal. No poll while Behind. Do not reconstruct events invalidated by publication. Return one reply after rechecking quit, loan and ownership. Ended uses the same correction and retry limits on its own boundary. Scope all temporary storage to its operation.

### Hook ownership and display

Allocate one stable zeroed scope and attempt slot with cfg.allocator. Keep the large host off the stack. Never copy live owners. Store a constant title and a 960 × 720 logical-point config with Normal keys, activation on explicit open and backend nil. Prepare ds.init at nominal scale 1, apply content, dp.init in Window mode with gp.Config capacities 8192 quads and 8192 labels, fill gp.Host.user with the attempt address, supply draw, on_init and on_close, leave Host.scene zero and call dp.attach. Check every result. Unissued resources remain app-owned.

Return gp.hooks() with only the empty resize, pointer, scroll, key and focus slots filled. Resident_Request.user is **&attempt.host**. Each auxiliary hook recovers the attempt through that Host's user. Keep the adapter's init/draw/close trio intact. Guard callback entry by active attempt, exact host and window pair and permitted phase, including startup before Live. Bind the borrowed window at successful on_init. Initial metrics arrive after init, so do not require current_metrics there. Map pointer enum names explicitly (ordinals differ), pass logical coordinates, deltas and precise to on_wheel, focus to on_active and all five metrics to on_resize. Map only Shift, Control, Option and Command on key Down, preserve repeat, decline unhandled keys. Scene Outcome.quit latches app quit even during startup. Errors from hooks latch detail and request stop via win.request_close when safe, or return false from init/draw. No hook runs a driver, publishes a tray or frees owners.

For h_resize fail only on err != .None or out.reject != .None. Unchanged nominal metrics are valid. Never request display from resize. For handled h_key return err == .None && out.reject == .None. Require valid integral scene metrics at resize and matching frame geometry at draw. Refused incompatible metrics stop the attempt. Ordinary ignored input does nothing. Call dp.draw exactly once per accepted borrowed frame with the same scene address. Never retain frame contents. Record a successful encoding separately from submission and completion. Gekko owns initial display, geometry invalidation, presentation, retries and drain. Request win.request_display only for actual changed non-resize interaction or successful live source publication needing display. No display tick on Wait, unchanged input, repeated Open or polling. Requests during callback delivery are coalesced by Gekko. Stop further work on a latched local error.

The window driver pairs its close hook with init entry. gp.hooks() separately pairs Host.on_close with **accepted** binding. Rejection unbinds without on_close. On accepted close record reason and drop window access, leaving the embedded renderer for gp to destroy. Never destroy dp or ds there. Even a failed begin with no callbacks owes Ended for an issued Open. Keep the host, painter wrapper, scene and title intact until the matching Ended callback has returned. Then dp.destroy while Host and scene remain valid, ds.destroy and clear the slot once. This also handles an unbound painter. No stale raw callback pointer is queued. Gekko owns quiescence before address reuse. A logical generation check cannot make freed memory safe.

### Failure precedence and release

* Record the first observed error and its original stage immutably. Process hook facts in delivery order before the enclosing operation result. At Ended keep both the driver's first reason and its independent failure, diagnostic and GPU snapshot. Local details survive generic Init_Rejected or Draw_Rejected. A terminal return repeating Ended is checked for agreement and counted once. Idle return cannot erase history.
* Bad initial input, allocation of the scope, host init, launch or attach failure stops startup. Later malformed updates are rejected and reported without evicting good data. Local preparation, scene, paint, failed init, native session and drain-timeout failures are attempt-local if Gekko ultimately retires safely. Report them, reconcile the toggle and require a new request or an already queued reopen. Never auto-loop on a bad snapshot. Native_Closed and Requested without failure are ordinary closures. A drain deadline never licenses freeing. Missing Ended or impossible accounting is fatal.
* After a committed update or activation with Native_Error at Replace and Behind, preserve the committed effect and follow the authoritative correction then resync order above. Never replay activation. On success report the recovered error. No resync after Quit. Persistent desynchronization, unexpected host guards/model faults, publication exhaustion, ownership loss, pump failure or driver-level failure latch terminal error. Cancel opens and return Quit at the earliest boundary. Lost_Ownership revokes authority immediately. Never reattach. An ordinary quit cannot convert errors to success.
* After driver return use th.invalidate once for every initialized host, including failed attach. It revokes routing, observes overflow, detaches if still attached and invalidates the embedded model. Do not also call th.detach. Require actual detach_attempted and successful status for normal owned shutdown, cleanup_complete, Zero and no installed token. Distinguish no installation, ownership loss and failed detach. A failed overflow check may prevent even the detach attempt. Record incomplete cleanup as fatal, preserve the Closing host until process exit and issue no more application calls. No repeated native detach or synthetic success. Similarly quarantine an impossible outstanding loan on premature driver return. The executable must exit with failure on these paths. Free normal allocations with their original allocator and unwind partial preparations with ownership flags.
* Final severity is incomplete cleanup, other terminal failure, recovered error, then clean. Within a class retain earliest failure. Keep separate first chronological error, driver and cleanup details even when severity changes. An expected injected failure is still an error in the report. Only its explicitly selected recovery test may accept it.

## Invariants and correspondence

Review these obligations before implementation. State validity is inductive from zero, plus a separately proved near-limit fixture with consistent prior counts. Use mathematical counts for proofs, checked unsigned fields in Odin and small finite domains for model exploration.

| Property | Lean statement and production comparison |
|---|---|
| Authority | A route effect requires one consumed and committed host poll or an explicitly tagged source command. No effect from rejected reports or wrong attempt. A committed external intent is emitted exactly once with unchanged payload even on replacement failure. Compare action, mask and flag in policy, origin and disposition at the adapter. The host's validation of native tokens is an assumption tested separately. |
| Exclusivity | For issued I, matching ends E and released loans R, 0 ≤ R ≤ E ≤ I, I − R ≤ 1. I − E = 1 exactly while a loan awaits Ended. E − R = 1 only in retired storage. Only preparation begun at Idle after release can issue, increment by one without wrap and bind the latest revision. Count unissued rollbacks separately. |
| Retirement | Only matching Ended moves a loan to Retired, including no-Live failures. No release from Closing, Draining, timeout, stale feedback, callback or duplicate Ended. Release consumes one retired claim after callback return. Done is absorbing. Successful return implies I = E = R and balanced attach/detach. |
| Progress conditions | Pending is a bit. Repeated Live opens leave admission unchanged. Pending after retirement with no cancellation and successful preparation at eligible Idle yields exactly one open. Quit is sticky, clears pending and precludes all further admission even when received during drain. Prove these conditional steps without assuming eventual GPU completion. |
| Freshness and errors | Accepted revision is monotone, applied never exceeds accepted, redraw requires a live changed publication or changed interaction, and new admission uses the latest revision. First failure is sticky, cleanup cannot overwrite it and teardown authority is consumed at most once. |

Define total pure functions in Verified.lean and prove initialization, step preservation by operation, branch implications and finite-trace induction. Include reachable positive examples for committed-but-behind, stale, delayed drain, failed admission, rejected init followed by recovery and quit while pending. No sorry, admits, new axioms or unchecked placeholders. Audit theorem dependencies and warnings. Resolve `L=$(mise where github:leanprover/lean4)` in the pinned checkout environment and require `$L/bin/lean --version` to show 4.36.0. Put its bin first on PATH for Raven and audit, set RAVEN_TOOL_LEAN to that absolute executable and bypass the unconfigured elan shim. In the staged project run `mise run build:port-raven`, then `.raven/raven lean prove odin/resident_app/proofs/Verified.lean` and the same with `lean olean`. Set `RAVEN_LEAN_SRC=odin/resident_app/proofs`, fresh absolute RAVEN_LEAN_OLEAN and RAVEN_LEAN_OUT, and clear inherited LEAN_PATH. Require Verified.olean at the module root. Eval.lean uses `import Verified`. Run `$L/bin/lean -DwarningAsError=true --run odin/resident_app/proofs/Eval.lean` with LEAN_PATH set to that olean directory alone. Pure evaluation vectors avoid introducing a runtime Lean ABI.

Generate deterministic versioned vectors from the proved definitions for all intent kinds, boolean guard combinations, lifecycle sequences, conflicting requests, failure orderings and zero, one, max−1, max boundaries. Require exact case IDs, count, schema, end marker and nonempty per-branch coverage. Decode checked unsigned fields, reject narrowing, duplicates, omissions and trailing data. Compare every production post-state and effect including zero effects from the real initializer and the same step called by run. Encode full-width vector quantities as pairs of checked u32 limbs, high first. ITF uses bounded indices as below. Never seed production from expected post-state. A test fixture may initialize only the reviewed reachable limit case. Proof covers scalar policy. Vector comparison tests the translation. Neither establishes native delivery, memory safety or actual GPU completion.

Specify independent Quint guards and safe invariants over pre/post facts. Store op = "init" initially and every operation plus all inputs in its post-state, including observed errors, stamps and callback facts. Use standalone `quint typecheck`, `quint test --backend rust` with named directed runs and per-test ITF, `quint run --backend rust --invariant safe` with seeds 7 and 20261216, at least 100 samples of up to 60 steps and five exported traces per seed. Use `--out-itf` patterns with {test} for directed and {seq} for random runs, in fresh seed-specific directories. Demand all five traces per seed with `--n-traces 5`.

**Finite correspondence.** Lean step takes State and Input and returns State × Effects with the above names and meanings. Use bounded naturals and explicit refusal at M = 2^64 − 1. Quint stores corresponding records, with case-sensitive enum tags, booleans, unsigned mask and zero defaults. Compare every field after conversion, including candidate, claims, optimistic state, rejection and retry effects. Compare scalar faults and notification payloads in replay. Check the resulting Event origin, disposition, native diagnostics and callback multiplicity separately in adapter tests. Prove dirty clears on accepted reprojection, quitting excludes correction/resync even on Ended, a failed Live hook prevents subsequent apply in that turn, and routing consumes its poll grant. Treat interactions inside hooks as executor behavior, with scalar Hook facts for changed, quit and fault. Test display calls separately.

* Normal Rust runs start at zero and use raw serial and revision indices 0..63 (stamps may include 64). Never substitute an artificial exhaustion threshold. At the exploration bound disable further increments. Include actual max mask in directed vectors.
* Near-limit mode starts at a reviewed reachable Idle cut after successful startup and fully released attempts. With B = M − 2, initialize serial, ended, released and accepted to B, initialized and attached true, everything else zero (a cut immediately after released storage returns to Idle, before arming the next turn). Prove this family for any positive B by accepting a skipped initial revision and iterating a successful open/close/release cycle. Replay constructs the fixture solely from the selected mode. In Quint use 0..2 offsets for those four counts, map j to B+j, and use −1 for absent outstanding, applied, candidate and absent effect identifiers (maps to zero). Present IDs, stamps, revision inputs and effect targets use the same offset map, with −1 also available for a zero input. Guard addition before lifting. Stale means a smaller representable stamp. At offset 2 a new Open must hit production exhaustion and quit. An offered revision 2 again is a duplicate, no greater value exists. Require separate directed witnesses for both limits and a final legal increment from 1 to 2. Host publication revision exhaustion is a distinct injected fatal host outcome.
* Run `quint verify --backend tlc --init nearInit --step tlcStep --invariant safe --max-steps 12` on the near-limit instance. Use single policy calls as steps, both boolean values, stamps and revisions −1..2, masks 0 or 1, commands Wait/Open/Close/Quit, poll kinds None/OpenDashboard/Quit/SetShowCost, outcomes Ok/Drop/Replace_Failed, faults None/Attempt/Publish/Exhausted/Terminal/Cleanup. Restrict choices to the above executor order, with unused fields fixed at zero or absent. Allow stutter at Done. Depth 12 covers initial admission and early failure paths. Longer recovery and exhaustion sequences belong to directed Rust runs. Require completed bounded search, positive states and no violation. Report actual depth, states and trace lengths separately.

Require directed final checkpoints and replayed reachability witnesses for stale rejection, coalescing, delayed drain, idle replacement and fresh reopen, failed preparation, rejected init then successful later Live and Ended, committed action plus failed publish then resync, quit during drain canceling pending and detach failure. For negated reachability checks accept only the expected invariant counterexample with a fresh ITF reaching the named predicate and satisfying safe throughout. A directed successful run with explicit final assertion can also establish reachability. Replay **every** directed, random and witness ITF through the importing Odin runner using the checkout's quint-odin decoder. Reject missing, empty, malformed, duplicate or unexpected files and unknown operations. Compare initialization and every step, state, counter, output and effect, consuming decoded inputs only. Copy any retained borrowed fields. Report seed, path, step, op, field, expected and actual on first divergence. Minimize deterministic failures, replay before and after the fix and retain only confirmed regression fixtures under resident_app/tests.

## Verification matrix

Run `mise exec -- python -B odin/resident_app/check.py` from root. Run `mise run test` as a separate repository gate in its own isolated project. Never invoke it recursively from check.py.

1. Preflight both `odin check odin/tray_host -no-entry-point` and its portable subdirectory with `-collection:gekko=vendor/gekko -custom-attribute:raven_checked,raven_wrap`. Require exit zero, then check the ordinary tray_host consumer build as well. Log exact failures. A failed prerequisite blocks dependent baselines and all negative controls, fails the run and leaves independent policy, Lean and Quint checks runnable. Do not whitelist the known error.
2. Invoke .agents/skills/odin-package-design/scripts/deps.py only for production entries policy, resident_app and consumer under odin/resident_app, with `--collection gekko=vendor/gekko --attribute raven_checked --attribute raven_wrap`. It runs odin build. Use subtree forbids for vendor/gekko on policy and quint-odin on all three. Never forbid an ancestor of the entry. Also retain compiler JSON via separate production object builds or linked builds with `-export-dependencies:json -export-dependencies-file:<fresh-path>`. Resolve source_files parents and compare exact project directories. Policy has only odin/resident_app/policy. App requires that directory and odin/resident_app, odin/tray_host, odin/tray_host/portable, odin/tray_model, odin/dashboard_scene, odin/dashboard_paint, vendor/gekko/status_item, vendor/gekko/scene_paint and vendor/gekko/window. Consumer additionally requires odin/resident_app/consumer. Reject replay, api_test, either Quint decoder and verification code from production. Check linked libraries separately.
3. Use `replay/replay_test.odin` (package replay, importing "../policy" and "../../../quint-odin" from the repository root, never vendor/raven/quint-odin) with named @(test) procedures for ITF and Lean vectors. Pass absolute manifests through RESIDENT_ITF_MANIFEST and RESIDENT_VECTOR_MANIFEST. Run `odin test odin/resident_app/replay -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -export-dependencies:json -export-dependencies-file:<fresh-path>` via the wrapper below. Require exact local directories replay, policy and root quint-odin. Destroy each stable decoded trace after comparison. No odin build, check or deps.py for all-test directories.
4. Separate `api_test/public_test.odin` (package api_test, importing ".." and public input packages) from consumer/main.odin. Use the same odin test export flags there, require app closure plus api_test and exclude resident_app/consumer and resident_app/replay by exact path. Account separately for transitive dependency tests such as dashboard_scene/replay_test.odin when ODIN_TEST is set. Compile and run the ordinary consumer separately with a documented public sample mode such as `--once` that quits after a successful idle pump via next. Default stays interactive. Keep smoke and internal tests in package resident_app. Require first-line `#+test` on every test-only Odin file introduced here. Guard both the refusal wrapper and ds.query_view observation seam with `when ODIN_TEST` and `@(private = "package")`. Verify absence by production same-package compile probes and privacy by importing probes. Avoid forbidden UI tokens even in comments and test strings. Run `python -B tests/ui_boundary.py` directly inside the staged project.

| Gate | Required evidence |
|---|---|
| Builds and imports | Require the gates above with collection and custom attribute flags, -vet, debug (-debug -o:none) and speed (-o:speed) for production builds and tests. |
| Routing | Initialize a heap-backed tray_host/portable.Core with tm.init on its model, tm.update, refresh_desired, begin_publication and commit_attach. Drive route and activate with synthetic stamped rows and feed the resulting reports through the production adapter. Cover all actions, invalid lifetime, revision, instance, generation, disabled, hidden, duplicate stale event, closed, overflow, failed replacement, correction and resync. Verify payloads and no repeated notification. Distinguish these rows from native polls. |
| Turn conflicts | Cover each optimistic edit with confirming, rejected and absent replacement. Verify one authoritative write, Behind plus queued Open corrected before retry, no resync on successful correction, and no host writes after tray Quit through Ended. Inject a Live hook failure during pump plus same-turn Open and verify Closing in next, pending reopen and no live apply. |
| Lifetime | Table-test the production executor and policy across startup prefixes, wrong-thread/reentry refusal, unissued rollback, startup draw, close during pump, direct Ended, delayed drain, stale hooks, duplicate opens, latest data during drain, cancellation, exhausted serial, quit in every phase, repeated feedback and cleanup errors. Inject only local failures or scalar observations. Never invent native completion. |
| Data and rendering | Loading, Error, Ready with distinct totals, empty source, invalid calendar, nil/negative slices, all five string bounds, 160/161-byte reasons, multiline fallback, 256 sessions, stale revision, live update, failed admission retaining prior data, mask/visibility corrections, resize, key quit, pointer mapping, wheel, focus and no display on idle or unchanged input. Confirm scene identity is stable per attempt. |
| Memory | Test allocator refusal at owned allocations and reverse rollback. Enable ODIN_TEST_TRACK_MEMORY and ODIN_TEST_FAIL_ON_BAD_MEMORY, inspect leaks and bad frees, track the public run allocator and require balanced app claims. Run native tests inline, one thread and one scenario per fresh process. Check exact executed test names and counts. Odin tracking does not certify OS reference counts. |

### Native acceptance

Use the production run path with an injected finite source and main-thread inline test in a separate foreground process per case, with a 30-second parent deadline and a shorter monotonic test deadline requesting orderly quit. Select a private test-only on_init refusal for one attempt through a test wrapper of the real callback. No fake backend, fake status result, renderer substitution or automation in the normal executable. Build and exercise the ordinary importing consumer independently, including a finite public-API invocation from an external test. The interactive executable must remain usable without a script.

1. Require detached update, real begin_accessory, successful attach and a stable installed slot/lifetime. Record successful positive-wait pumps and real poll_one attempts while Idle and Live. Require an initial idle interval with zero requests to draw.
2. Inject Open for A. Wait for Live(1), successful dp.draw on the applied scene A and a matching win.gpu_snapshot with settled true, submitted = finished = completed > 0, failed = 0. Require a positive encoded sequence covered by that settled count. Send a duplicate open without a second admission. Only then inject Close. Require Requested Ended(1) with healthy final counts, one accepted close and release after Ended.
3. Observe later Idle(1) with the same item. Inject B with changed visible tray data and different dashboard aggregate. Require model acceptance and actual successful replacement with increased installed revision, no new attach, no draw while idle. Observe B committed before requesting Open. Require Live(2), actual scene query matching B, draw and a fresh settled positive completion for attempt 2. Quit while live. Require final Ended(2), consistent driver result, balanced loans, one successful detach, cleanup_complete, no unexpected errors and clean process exit. Never count the first attempt's counters twice.
4. In a fresh recovery process deliberately return false from the first Host.on_init after real binding. Require exactly one attempted init, Init_Rejected Ended with no Live, no accepted Host.on_close or submitted frame, followed by release. Require a subsequent explicit Open with a distinct serial, accepted init, real completed frame, quit and clean release. Match only that specific recorded failure. Missing native capability, display, tool or Metal support is an unmet gate.

Label commands and refusal as injected. Label status publication, pump/poll outcomes, driver phases, adapter calls and GPU results by their actual sources. Do not claim a native row click from an Empty poll, a native close from Requested, delayed drain from immediate Ended, or presentation from a draw count alone.

### Evidence and controls

Create an exclusive `.raven/resident-app.<nonce>/` (R). Use separate ODIN_BUILD_ROOT=R/<stage> for each mode, package invocation, scenario and control. For package P compute H(P) as `<ODIN_BUILD_ROOT>/<basename>-<sha256(os.fsencode(P.resolve())).hexdigest()[:12]>`. Anchor stage work in H(original resident_app), including TMPDIR, compiler caches, probes, copies, scratch and mutant source trees. Invoke `python -B scripts/odin-build.py build <package> ...` for executables and `... test <package> ...` for tests. Never pass -out: to this wrapper. It creates H(actual package)/<basename> or <basename>-test using the exact source path compiled, including staged paths. Record those paths and hashes. Use direct odin check for production libraries and direct object builds with explicit output inside H for retained library exports. Pass `-keep-executable` on every odin test. For each native case select its fully qualified ODIN_TEST_NAMES and ODIN_TEST_INLINE=true. Since odin test runs the executable immediately, use a private test harness environment value RESIDENT_SMOKE=stage to emit just a staging marker before any native work. Require successful staging and hash the retained executable. Launch that exact binary directly in a fresh foreground child with RESIDENT_SMOKE set to the matching case and a 30-second timeout. Reject absent or unknown modes. Staging never counts as smoke evidence. Only the direct run may satisfy the scenario checks.

* For CWD-sensitive commands make a source mirror inside stage scratch, excluding output trees, VCS metadata and links escaping the mirror. Copy real source directories preserving relative paths, including submodule sources, mise.toml, cli, scripts, .agents helper, tests, vendor/raven, lean-odin and root quint-odin. Check input hashes against originals. Use that mirror as project root with a precreated real empty .raven and RAVEN_BUILD_ROOT in sibling stage scratch. Run mise tasks from the mirror with the pinned environment, verifying the resolved task directory. This confines builds:prepare and .raven/raven. No writes to shared build locations or git.
* Run deps.py and tests/ui_boundary.py there so even nested helper calls resolve only mirrored sources and create .raven/deps.* there. Run Raven there with `raven lean audit-file axioms FILE` and Audit.lean available, confining .raven/audit/run.*. Give each standalone Quint command a private working directory under H and absolute model and trace paths, including TLC's CWD-relative _apalache-out. Resolve tools from the existing pinned installation. Give Quint a scratch HOME with a real .quint directory populated by copying the preinstalled rust-evaluator-v0.8.0 and apalache-dist-0.62.4 from the original readable ~/.quint, preserving executable bits and layout. Redirect Java user.home and temporary directory there too. No downloads, home writes or new dependencies. Missing tools or refused stages remain unverified.
* Keep fresh binaries, ITF, Lean products, dependency exports and complete logs inside R. Use foreground children only. Drain both output streams to completion and wait for exit. On timeout terminate and reap the owned child, recording failure regardless of partial success markers.

Write a running manifest before launch and finalize atomically after all stages. Include tool versions, source and executable hashes, argv, working directory, seeds, deadlines, elapsed time, final exit status or signal, timeout flag, complete absolute log path and artifact hashes per stage. Require end-of-log and structured scenario completion with exact ordered IDs, matching counts and no extra failures, leak, panic or validation diagnostics. An absent or incomplete manifest, skipped gate, refusal, timeout, stale output or truncated log cannot pass. Record repository-wide and package statuses separately. Keep coordinator evidence separate from local checks.

Run all pristine baselines successfully before negative controls. In isolated copies require exactly one intended edit and a successful equivalent pristine build and run. Verify the binary used the staged sources. Break stale routing, release before Ended and quit dominance separately and require the predicted first replay mismatch. Falsify one proved conclusion and require the named theorem error. Corrupt an expected vector field and require the matching comparison error. Remove the second completion, reuse the first serial, lose the recovery failure, truncate the log and inject a leak in separate copies of passing evidence. Require the precise checker rejection in each case. Compile a valid importing probe before testing private visibility. Generic nonzero exit, unrelated error, crash or timeout never qualifies. Report proof, bounded exploration, executable correspondence and native observations independently.
