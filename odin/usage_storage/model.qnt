// Bounded model of odin/usage_storage commit decisions, mirroring
// decide.odin (decide_prefs_save / decide_index_install) and
// proofs/Verified.lean. Every action records its inputs in op_*
// fields; the Odin replay driver (replay/main.odin) drives the real
// production decide procs with exactly those inputs and compares
// every modelled observable after init and each step.
//
// Modelling choices:
// - Digests are abstracted by an explicit match input (op_b): the
//   production driver reconstructs a token digest that matches iff
//   op_b == 1, so serial+digest equality in decide_prefs_save is
//   exercised exactly. Serials use the production bound MAXV like
//   gauge_app/model.qnt; check.py stages a MAXV=8 copy for TLC.
// - InstallIndexUnsynced / SavePrefsUnsynced model post-rename
//   directory-sync failure: the new generation stays visible and
//   writes freeze until CrashReopen (reopen).
// - ClearIndex touching preferences is excluded by construction and
//   by the clear_independent_run witness (and the M6 mutation).
module usage_storage {
  pure val MAXV = 18446744073709551615

  type St = {
    locked: bool, prefs_present: bool, prefs_serial: int, frozen: bool,
    index_present: bool, index_serial: int,
    stage_exists: bool, stage_ticket: int, stage_epoch: int,
    stage_base_present: bool, stage_base_serial: int,
    live_ticket: int, live_epoch: int, canceled: bool, stopping: bool,
    op: str, op_a: int, op_b: int, op_c: int, op_flag: bool, op_outcome: str,
    eff_ok: bool, eff_commit: str, eff_error: str,
  }

  var st: St

  pure val initSt = {
    locked: false, prefs_present: false, prefs_serial: 0, frozen: false,
    index_present: false, index_serial: 0,
    stage_exists: false, stage_ticket: 0, stage_epoch: 0,
    stage_base_present: false, stage_base_serial: 0,
    live_ticket: 0, live_epoch: 0, canceled: false, stopping: false,
    op: "init", op_a: 0, op_b: 0, op_c: 0, op_flag: false, op_outcome: "",
    eff_ok: false, eff_commit: "None", eff_error: "None",
  }

  // Every operation overwrites all nine observation fields before reading
  // state. Only TLC coalesces their safe values. Preserve invalid effects
  // verbatim so a violation remains visible in the counterexample.
  pure val recordTrace = true

  pure def validEffect(post: St): bool =
    (post.eff_commit == "None" or post.eff_commit == "Replaced" or post.eff_commit == "Replaced_Unsynced") and
    (not(post.eff_ok) or post.eff_error == "None")

  pure def searchState(post: St): St =
    if (recordTrace or not(validEffect(post))) post
    else { ...post, op: "", op_a: 0, op_b: 0, op_c: 0, op_flag: false, op_outcome: "",
           eff_ok: false, eff_error: "None", eff_commit: "None" }

  pure def applyOp(s0: St, op: str, a: int, b: int, c: int, flag: bool): St = {
    val s = { ...s0, op: op, op_a: a, op_b: b, op_c: c, op_flag: flag,
              op_outcome: "", eff_ok: false, eff_commit: "None", eff_error: "None" }
    if (op == "Acquire") {
      if (s.locked) { ...s, eff_error: "Busy" }
      else { ...s, locked: true, eff_ok: true }
    } else if (op == "LoadPrefs") {
      val err = if (a == 0) "None" else if (a == 1) "Missing"
                else if (a == 2) "Corrupt" else if (a == 3) "Unsupported" else "Unsafe"
      { ...s, eff_ok: a == 0, eff_error: err, op_outcome: err }
    } else if (op == "SavePrefs" or op == "SavePrefsUnsynced") {
      // decide_prefs_save(expected=(flag,a,digest-match=b), current, frozen)
      val conflict = if (flag) (not(s.prefs_present) or a != s.prefs_serial or b != 1)
                     else s.prefs_present
      val exhausted = s.prefs_present and s.prefs_serial >= MAXV and not(conflict)
      if (s.frozen) { ...s, eff_error: "Frozen" }
      else if (conflict) { ...s, eff_error: "Conflict" }
      else if (exhausted) { ...s, eff_error: "Exhausted" }
      else if (op == "SavePrefsUnsynced")
        { ...s, prefs_present: true, prefs_serial: s.prefs_serial + 1, frozen: true,
          eff_ok: true, eff_commit: "Replaced_Unsynced" }
      else
        { ...s, prefs_present: true, prefs_serial: s.prefs_serial + 1,
          eff_ok: true, eff_commit: "Replaced" }
    } else if (op == "StageIndex") {
      { ...s, stage_exists: true, stage_ticket: a, stage_epoch: b,
        stage_base_present: flag, stage_base_serial: c, eff_ok: true }
    } else if (op == "InstallIndex" or op == "InstallIndexUnsynced") {
      // decide_index_install(stage, live=(a,b), canceled, stopping, base, current, frozen)
      val decision = not(s.frozen) and not(s.canceled) and not(s.stopping) and
        s.stage_ticket != 0 and s.stage_ticket == a and
        s.stage_epoch != 0 and s.stage_epoch == b and
        s.stage_base_present == s.index_present and
        (not(s.stage_base_present) or s.stage_base_serial == s.index_serial)
      if (not(s.stage_exists)) { ...s, eff_error: "NoStage" }
      else if (not(decision)) { ...s, eff_error: "Conflict" }
      else if (s.index_serial >= MAXV) { ...s, eff_error: "Exhausted" }
      else if (op == "InstallIndexUnsynced")
        { ...s, stage_exists: false, index_present: true, index_serial: s.index_serial + 1,
          frozen: true, eff_ok: true, eff_commit: "Replaced_Unsynced" }
      else
        { ...s, stage_exists: false, index_present: true, index_serial: s.index_serial + 1,
          eff_ok: true, eff_commit: "Replaced" }
    } else if (op == "FailStage") {
      { ...s, stage_exists: false, eff_error: "IO" }
    } else if (op == "ClearIndex") {
      if (s.frozen) { ...s, eff_error: "Frozen" }
      else { ...s, index_present: false, index_serial: 0, eff_ok: true, eff_commit: "Replaced" }
    } else if (op == "CrashReopen") {
      { ...s, stage_exists: false, locked: false, frozen: false, canceled: false, eff_ok: true }
    } else if (op == "Cancel") {
      { ...s, canceled: true, eff_ok: true }
    } else if (op == "Quit") {
      { ...s, stopping: true, eff_ok: true }
    } else if (op == "NewJob") {
      { ...s, live_ticket: a, live_epoch: b, canceled: false, eff_ok: true }
    } else if (op == "EditEpoch") {
      if (s.live_epoch >= MAXV) { ...s, stopping: true, eff_ok: true }
      else { ...s, live_epoch: s.live_epoch + 1, eff_ok: true }
    } else s
  }

  pure def trans(s0: St, op: str, a: int, b: int, c: int, flag: bool): St =
    searchState(applyOp(s0, op, a, b, c, flag))

  action init = all { st' = initSt }

  action doAcquire: bool = all { st' = trans(st, "Acquire", 0, 0, 0, false) }
  action doLoadPrefs(a: int): bool = all {
    a >= 0 and a <= 4, st' = trans(st, "LoadPrefs", a, 0, 0, false) }
  action doSavePrefs(exp_serial: int, digest_match: int, exp_present: bool): bool = all {
    exp_serial >= 0 and exp_serial <= MAXV and digest_match >= 0 and digest_match <= 1,
    st' = trans(st, "SavePrefs", exp_serial, digest_match, 0, exp_present) }
  action doSavePrefsUnsynced(exp_serial: int, digest_match: int, exp_present: bool): bool = all {
    exp_serial >= 0 and exp_serial <= MAXV and digest_match >= 0 and digest_match <= 1,
    st' = trans(st, "SavePrefsUnsynced", exp_serial, digest_match, 0, exp_present) }
  action doStageIndex(ticket: int, epoch: int, base_serial: int, base_present: bool): bool = all {
    ticket >= 0 and ticket <= MAXV and epoch >= 0 and epoch <= MAXV and
    base_serial >= 0 and base_serial <= MAXV,
    st' = trans(st, "StageIndex", ticket, epoch, base_serial, base_present) }
  action doInstallIndex(ticket: int, epoch: int): bool = all {
    ticket >= 0 and ticket <= MAXV and epoch >= 0 and epoch <= MAXV,
    st' = trans(st, "InstallIndex", ticket, epoch, 0, false) }
  action doInstallIndexUnsynced(ticket: int, epoch: int): bool = all {
    ticket >= 0 and ticket <= MAXV and epoch >= 0 and epoch <= MAXV,
    st' = trans(st, "InstallIndexUnsynced", ticket, epoch, 0, false) }
  action doFailStage: bool = all { st' = trans(st, "FailStage", 0, 0, 0, false) }
  action doClearIndex: bool = all { st' = trans(st, "ClearIndex", 0, 0, 0, false) }
  action doCrashReopen: bool = all { st' = trans(st, "CrashReopen", 0, 0, 0, false) }
  action doCancel: bool = all { st' = trans(st, "Cancel", 0, 0, 0, false) }
  action doQuit: bool = all { st' = trans(st, "Quit", 0, 0, 0, false) }
  action doNewJob(ticket: int, epoch: int): bool = all {
    ticket >= 0 and ticket <= MAXV and epoch >= 0 and epoch <= MAXV,
    st' = trans(st, "NewJob", ticket, epoch, 0, false) }
  action doEditEpoch: bool = all { st' = trans(st, "EditEpoch", 0, 0, 0, false) }

  // Nondet choices are scoped per branch (same discipline as
  // gauge_app/model.qnt) so TLC enumerates only consumed inputs.
  action step = any {
    {
      nondet o = Set("Acquire", "FailStage", "ClearIndex", "CrashReopen",
                     "Cancel", "Quit", "EditEpoch").oneOf()
      if (o == "Acquire") doAcquire
      else if (o == "FailStage") doFailStage
      else if (o == "ClearIndex") doClearIndex
      else if (o == "CrashReopen") doCrashReopen
      else if (o == "Cancel") doCancel
      else if (o == "Quit") doQuit
      else doEditEpoch
    },
    {
      nondet a = Set(0, 1, 2, 3, 4).oneOf()
      doLoadPrefs(a)
    },
    {
      nondet a = Set(0, 1, 2, 3).oneOf()
      nondet b = Set(0, 1).oneOf()
      nondet f = Set(true, false).oneOf()
      doSavePrefs(a, b, f)
    },
    {
      nondet a = Set(0, 1, 2, 3).oneOf()
      nondet b = Set(0, 1).oneOf()
      nondet f = Set(true, false).oneOf()
      doSavePrefsUnsynced(a, b, f)
    },
    {
      nondet a = Set(0, 1, 2, 3).oneOf()
      nondet b = Set(0, 1, 2, 3).oneOf()
      nondet c = Set(0, 1, 2, 3).oneOf()
      nondet f = Set(true, false).oneOf()
      doStageIndex(a, b, c, f)
    },
    {
      nondet a = Set(0, 1, 2, 3).oneOf()
      nondet b = Set(0, 1, 2, 3).oneOf()
      doInstallIndex(a, b)
    },
    {
      nondet a = Set(0, 1, 2, 3).oneOf()
      nondet b = Set(0, 1, 2, 3).oneOf()
      doInstallIndexUnsynced(a, b)
    },
    {
      nondet a = Set(0, 1, 2, 3).oneOf()
      nondet b = Set(0, 1, 2, 3).oneOf()
      doNewJob(a, b)
    },
  }

  val safe =
    st.prefs_serial >= 0 and st.prefs_serial <= MAXV and
    st.index_serial >= 0 and st.index_serial <= MAXV and
    st.stage_ticket >= 0 and st.stage_ticket <= MAXV and
    st.stage_epoch >= 0 and st.stage_epoch <= MAXV and
    st.stage_base_serial >= 0 and st.stage_base_serial <= MAXV and
    st.live_ticket >= 0 and st.live_ticket <= MAXV and
    st.live_epoch >= 0 and st.live_epoch <= MAXV and
    (not(st.prefs_present) or st.prefs_serial >= 1) and
    (not(st.index_present) or st.index_serial >= 1) and
    (st.index_present or st.index_serial == 0) and
    validEffect(st)

  run acquire_run =
    init.then(doAcquire).then(doAcquire)
      .expect(st.locked and st.eff_error == "Busy" and not(st.eff_ok))

  run save_from_missing_run =
    init.then(doAcquire).then(doSavePrefs(0, 0, false))
      .expect(st.prefs_present and st.prefs_serial == 1 and st.eff_commit == "Replaced")

  run stale_save_run =
    init.then(doSavePrefs(0, 0, false)).then(doSavePrefs(0, 0, false))
      .expect(st.prefs_serial == 1 and st.eff_error == "Conflict")

  run stage_install_run =
    init.then(doAcquire).then(doNewJob(7, 3)).then(doStageIndex(7, 3, 0, false))
      .then(doInstallIndex(7, 3))
      .expect(st.index_present and st.index_serial == 1 and not(st.stage_exists) and st.eff_ok)

  run stale_epoch_run =
    init.then(doStageIndex(7, 2, 0, false)).then(doInstallIndex(7, 3))
      .expect(not(st.index_present) and st.eff_error == "Conflict" and not(st.eff_ok))

  run crash_orphan_run =
    init.then(doStageIndex(7, 3, 0, false)).then(doCrashReopen).then(doInstallIndex(7, 3))
      .expect(not(st.index_present) and st.eff_error == "NoStage" and not(st.locked))

  run clear_independent_run =
    init.then(doSavePrefs(0, 0, false)).then(doStageIndex(7, 3, 0, false))
      .then(doInstallIndex(7, 3)).then(doClearIndex)
      .expect(st.prefs_present and st.prefs_serial == 1 and not(st.index_present))

  run unsynced_frozen_run =
    init.then(doSavePrefsUnsynced(0, 0, false)).then(doSavePrefs(1, 1, true))
      .expect(st.frozen and st.prefs_serial == 1 and st.eff_error == "Frozen")

  run duplicate_install_run =
    init.then(doStageIndex(7, 3, 0, false)).then(doInstallIndex(7, 3)).then(doInstallIndex(7, 3))
      .expect(st.index_serial == 1 and st.eff_error == "NoStage")
}
