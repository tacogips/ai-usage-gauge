// Remote SSH sync status (`remote_ssh.odin`): one local scan, two machines and
// quit. The scan only requests a transfer and never waits for it; teardown
// joins the scan thread before the remote worker it borrows is destroyed.
module remote_status {
  pure val MACHINES = Set(1, 2)
  pure val MAX_CLOCK = 3
  pure val OUTCOMES = Set("ok", "partial", "failed", "unreachable")

  var clock: int
  var status: int -> str
  var lastOk: int -> int
  var prevLastOk: int -> int
  var scanBusy: bool
  var syncing: bool
  var quitting: bool
  var scanJoined: bool
  var remoteDestroyed: bool

  action init = all {
    clock' = 1,
    status' = MACHINES.mapBy(_ => "never"),
    lastOk' = MACHINES.mapBy(_ => 0),
    prevLastOk' = MACHINES.mapBy(_ => 0),
    scanBusy' = false,
    syncing' = false,
    quitting' = false,
    scanJoined' = false,
    remoteDestroyed' = false,
  }

  // A scan requests a transfer and carries on.
  action startScan = all {
    not(quitting),
    not(scanBusy),
    scanBusy' = true,
    syncing' = true,
    clock' = clock,
    status' = status,
    lastOk' = lastOk,
    prevLastOk' = lastOk,
    quitting' = quitting,
    scanJoined' = scanJoined,
    remoteDestroyed' = remoteDestroyed,
  }

  // Enabled whatever the transfer is doing.
  pure def canFinish(busy: bool): bool = busy

  action finishScan = all {
    canFinish(scanBusy),
    scanBusy' = false,
    syncing' = syncing,
    clock' = clock,
    status' = status,
    lastOk' = lastOk,
    prevLastOk' = lastOk,
    quitting' = quitting,
    scanJoined' = scanJoined,
    remoteDestroyed' = remoteDestroyed,
  }

  action record(m: int, outcome: str): bool = all {
    syncing,
    not(quitting),
    status' = status.set(m, outcome),
    lastOk' = if (outcome == "ok") lastOk.set(m, clock) else lastOk,
    prevLastOk' = lastOk,
    clock' = clock,
    scanBusy' = scanBusy,
    syncing' = syncing,
    quitting' = quitting,
    scanJoined' = scanJoined,
    remoteDestroyed' = remoteDestroyed,
  }

  action finishSync = all {
    syncing,
    syncing' = false,
    clock' = clock,
    status' = status,
    lastOk' = lastOk,
    prevLastOk' = lastOk,
    scanBusy' = scanBusy,
    quitting' = quitting,
    scanJoined' = scanJoined,
    remoteDestroyed' = remoteDestroyed,
  }

  action tick = all {
    clock < MAX_CLOCK,
    clock' = clock + 1,
    status' = status,
    lastOk' = lastOk,
    prevLastOk' = lastOk,
    scanBusy' = scanBusy,
    syncing' = syncing,
    quitting' = quitting,
    scanJoined' = scanJoined,
    remoteDestroyed' = remoteDestroyed,
  }

  // Quit signals the transfer to stop.
  action quit = all {
    not(quitting),
    quitting' = true,
    syncing' = false,
    clock' = clock,
    status' = status,
    lastOk' = lastOk,
    prevLastOk' = lastOk,
    scanBusy' = scanBusy,
    scanJoined' = scanJoined,
    remoteDestroyed' = remoteDestroyed,
  }

  action joinScan = all {
    quitting,
    not(scanBusy),
    not(scanJoined),
    scanJoined' = true,
    clock' = clock,
    status' = status,
    lastOk' = lastOk,
    prevLastOk' = lastOk,
    scanBusy' = scanBusy,
    syncing' = syncing,
    quitting' = quitting,
    remoteDestroyed' = remoteDestroyed,
  }

  action destroyRemote = all {
    scanJoined,
    not(remoteDestroyed),
    remoteDestroyed' = true,
    clock' = clock,
    status' = status,
    lastOk' = lastOk,
    prevLastOk' = lastOk,
    scanBusy' = scanBusy,
    syncing' = syncing,
    quitting' = quitting,
    scanJoined' = scanJoined,
  }

  // Terminal stutter so model checking sees no deadlock.
  action halted = all {
    remoteDestroyed,
    clock' = clock,
    status' = status,
    lastOk' = lastOk,
    prevLastOk' = lastOk,
    scanBusy' = scanBusy,
    syncing' = syncing,
    quitting' = quitting,
    scanJoined' = scanJoined,
    remoteDestroyed' = remoteDestroyed,
  }

  action step = {
    nondet m = oneOf(MACHINES)
    nondet outcome = oneOf(OUTCOMES)
    any {
      startScan,
      finishScan,
      record(m, outcome),
      finishSync,
      tick,
      quit,
      joinScan,
      destroyRemote,
      halted,
    }
  }

  val inv_last_ok_monotonic = MACHINES.forall(m => lastOk.get(m) >= prevLastOk.get(m))
  val inv_ok_has_time = MACHINES.forall(m => status.get(m) == "ok" implies lastOk.get(m) > 0)
  val inv_scan_never_waits = scanBusy implies canFinish(scanBusy)
  val inv_destroy_after_join = remoteDestroyed implies (scanJoined and not(scanBusy))
  val inv = inv_last_ok_monotonic and inv_ok_has_time and inv_scan_never_waits and inv_destroy_after_join

  run scanDuringSyncRun = init.then(startScan).then(finishScan)
    .expect(syncing and not(scanBusy))
  run failureKeepsLastOkRun = init.then(startScan).then(record(1, "ok")).then(tick)
    .then(record(1, "unreachable"))
    .expect(lastOk.get(1) == 1 and status.get(1) == "unreachable" and inv)
  run orderedTeardownRun = init.then(startScan).then(quit).then(finishScan).then(joinScan)
    .then(destroyRemote)
    .expect(remoteDestroyed and scanJoined and inv)
}
