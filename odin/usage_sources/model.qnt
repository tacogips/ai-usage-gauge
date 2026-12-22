// Bounded model of odin/usage_sources value-level decisions: checkpoint
// selection (I1), LF framing (I2), Codex session/turn transitions, winner
// choice (I4), uncached-input conservation, and atomic publication with
// rollback (I3/I5). Every action records its inputs in op_* fields; replay
// (odin/usage_sources/replay/main.odin) feeds only those recorded inputs to
// the production Odin procedures and compares every post-state observable.
//
// Staged state (complete/observed/ctx/winner) is mutated by framing,
// session, turn and candidate actions; committed state changes only on
// publish/reuse. Rollback restores staged from committed. Not modelled:
// JSON decoding, filesystem syscalls, allocator failure ordinals and exact
// string contents. Those are covered by native Odin tests.
module usage_sources {
  pure val MAX_GEN = 6
  pure val LINE_LIMIT = 4
  pure val MAX_OBSERVED = 40

  type Ctx = { session: str, model: str, effort: str, directory: str }
  type St = {
    complete: int, observed: int, line_len: int, line_phys: int,
    discarding: bool, ctx: Ctx,
    winner_secs: int, winner_nanos: int, has_winner: bool,
    gen: int,
    committed_complete: int, committed_observed: int, committed_ctx: Ctx,
    committed_winner_secs: int, committed_winner_nanos: int,
    committed_has_winner: bool, committed_gen: int,
    committed_line_len: int, committed_line_phys: int, committed_discarding: bool,
    res: str,
    op_byte: str, op_id: str, op_dir: str, op_model: str, op_effort: str,
    op_source: str, op_secs: int, op_nanos: int, op_size: int,
    op_complete: int, op_observed: int,
  }

  var st: St

  // I1: shrink below observed, changed stamps at equal size, or any failed
  // prerequisite rescans; growth verifies; identical binding reuses.
  pure def checkpoint(present: bool, binding: bool, reliable: bool, identity: bool,
      comp: int, obs: int, fsize: int, stamps: bool): str =
    if (not(present) or not(binding) or not(reliable) or not(identity) or comp > obs or fsize < obs)
      "Rescan"
    else if (fsize > obs) "Verify_Growth"
    else if (stamps) "Reuse"
    else "Rescan"

  // H4: post-read recheck. Equal size needs matching stamps; replacement or
  // shrink always rejects; strict growth rejects unless the host declared the
  // file append-only, in which case the retained tail is verified next.
  pure def recheck(same_file: bool, old_size: int, new_size: int, stamps: bool, eligible: bool): str =
    if (not(same_file) or new_size < old_size) "Changed"
    else if (new_size == old_size) (if (stamps) "Accept" else "Changed")
    else if (eligible) "Verify_Tail"
    else "Changed"

  // I2: bytes before LF count against the limit (CR included); at limit+1 the
  // row discards through LF and is counted oversized once.
  pure def frame_step(len: int, disc: bool, byte: str): str =
    if (byte == "\n") (if (disc) "Oversized" else "Complete")
    else if (disc) "Discard"
    else if (len >= LINE_LIMIT) "Discard"
    else "Append"

  // Codex: a different nonempty session id clears model+effort; directory is
  // always replaced. A nonempty turn model replaces model+effort.
  pure def session_meta(c: Ctx, id: str, dir: str): Ctx =
    if (id != "" and id != c.session)
      { session: id, model: "", effort: "", directory: dir }
    else
      { session: c.session, model: c.model, effort: c.effort, directory: dir }

  pure def turn_context(c: Ctx, model: str, effort: str): Ctx =
    if (model != "") { session: c.session, model: model, effort: effort, directory: c.directory }
    else c

  // I4: Claude keeps the greatest timestamp (later traversal breaks ties);
  // Codex and Antigravity take the last occurrence even when backdated.
  pure def winner_replaced(source: str, old_secs: int, old_nanos: int, new_secs: int, new_nanos: int): bool =
    if (source != "claude") true
    else if (new_secs != old_secs) new_secs > old_secs
    else new_nanos >= old_nanos

  pure def uncached(input: int, cached: int): int =
    if (cached >= input) 0 else input - cached

  pure def conservation(input: int, cached: int): bool =
    uncached(input, cached) + cached == if (input >= cached) input else cached

  pure val initCtx = { session: "stem", model: "", effort: "", directory: "" }

  action init = all {
    st' = {
      complete: 0, observed: 0, line_len: 0,
      line_phys: 0, discarding: false, ctx: initCtx,
      winner_secs: 0, winner_nanos: 0, has_winner: false,
      gen: 0, committed_complete: 0, committed_observed: 0,
      committed_ctx: initCtx, committed_winner_secs: 0, committed_winner_nanos: 0,
      committed_has_winner: false, committed_gen: 0,
      committed_line_len: 0, committed_line_phys: 0, committed_discarding: false, res: "Init",
      op_byte: "", op_id: "", op_dir: "",
      op_model: "", op_effort: "", op_source: "",
      op_secs: 0, op_nanos: 0, op_size: 0,
      op_complete: 0, op_observed: 0 },
  }

  action doReuse(): bool = all {
    st.gen < MAX_GEN,
    checkpoint(true, true, true, true, st.complete, st.observed, st.observed, true) == "Reuse",
    val s = st
    st' = {
      complete: s.complete, observed: s.observed, line_len: s.line_len,
      line_phys: s.line_phys, discarding: s.discarding, ctx: s.ctx,
      winner_secs: s.winner_secs, winner_nanos: s.winner_nanos, has_winner: s.has_winner,
      gen: s.gen + 1, committed_complete: s.complete, committed_observed: s.observed,
      committed_ctx: s.ctx, committed_winner_secs: s.winner_secs, committed_winner_nanos: s.winner_nanos,
      committed_has_winner: s.has_winner, committed_gen: s.gen + 1,
      committed_line_len: s.line_len, committed_line_phys: s.line_phys, committed_discarding: s.discarding, res: "Reuse",
      op_byte: s.op_byte, op_id: s.op_id, op_dir: s.op_dir,
      op_model: s.op_model, op_effort: s.op_effort, op_source: s.op_source,
      op_secs: s.op_secs, op_nanos: s.op_nanos, op_size: s.observed,
      op_complete: s.complete, op_observed: s.observed },
  }

  action doResume(fsize: int): bool = all {
    st.gen < MAX_GEN,
    fsize > st.observed and fsize <= MAX_OBSERVED,
    checkpoint(true, true, true, true, st.complete, st.observed, fsize, true) == "Verify_Growth",
    val s = st
    st' = {
      complete: s.complete, observed: fsize, line_len: s.line_len,
      line_phys: s.line_phys, discarding: s.discarding, ctx: s.ctx,
      winner_secs: s.winner_secs, winner_nanos: s.winner_nanos, has_winner: s.has_winner,
      gen: s.gen, committed_complete: s.committed_complete, committed_observed: s.committed_observed,
      committed_ctx: s.committed_ctx, committed_winner_secs: s.committed_winner_secs, committed_winner_nanos: s.committed_winner_nanos,
      committed_has_winner: s.committed_has_winner, committed_gen: s.committed_gen,
      committed_line_len: s.committed_line_len, committed_line_phys: s.committed_line_phys, committed_discarding: s.committed_discarding, res: "Resume",
      op_byte: s.op_byte, op_id: s.op_id, op_dir: s.op_dir,
      op_model: s.op_model, op_effort: s.op_effort, op_source: s.op_source,
      op_secs: s.op_secs, op_nanos: s.op_nanos, op_size: fsize,
      op_complete: s.complete, op_observed: s.observed },
  }

  action doRescan(fsize: int): bool = all {
    st.gen < MAX_GEN,
    fsize >= 0 and fsize <= MAX_OBSERVED,
    checkpoint(true, true, true, true, st.complete, st.observed, fsize, true) == "Rescan",
    val s = st
    st' = {
      complete: 0, observed: fsize, line_len: 0,
      line_phys: 0, discarding: false, ctx: initCtx,
      winner_secs: 0, winner_nanos: 0, has_winner: false,
      gen: s.gen, committed_complete: s.committed_complete, committed_observed: s.committed_observed,
      committed_ctx: s.committed_ctx, committed_winner_secs: s.committed_winner_secs, committed_winner_nanos: s.committed_winner_nanos,
      committed_has_winner: s.committed_has_winner, committed_gen: s.committed_gen,
      committed_line_len: s.committed_line_len, committed_line_phys: s.committed_line_phys, committed_discarding: s.committed_discarding, res: "Rescan",
      op_byte: s.op_byte, op_id: s.op_id, op_dir: s.op_dir,
      op_model: s.op_model, op_effort: s.op_effort, op_source: s.op_source,
      op_secs: s.op_secs, op_nanos: s.op_nanos, op_size: fsize,
      op_complete: s.complete, op_observed: s.observed },
  }

  action doFrame(byte: str): bool = all {
    st.observed < MAX_OBSERVED,
    val s = st
    val act = frame_step(s.line_len, s.discarding, byte)
    st' = {
      complete: if (act == "Complete" or act == "Oversized") s.complete + s.line_phys + 1 else s.complete, observed: s.observed + 1, line_len: if (byte == "\n") 0 else if (act == "Append") s.line_len + 1 else s.line_len,
      line_phys: if (byte == "\n") 0 else s.line_phys + 1, discarding: if (byte == "\n") false else (act == "Discard" or s.discarding), ctx: s.ctx,
      winner_secs: s.winner_secs, winner_nanos: s.winner_nanos, has_winner: s.has_winner,
      gen: s.gen, committed_complete: s.committed_complete, committed_observed: s.committed_observed,
      committed_ctx: s.committed_ctx, committed_winner_secs: s.committed_winner_secs, committed_winner_nanos: s.committed_winner_nanos,
      committed_has_winner: s.committed_has_winner, committed_gen: s.committed_gen,
      committed_line_len: s.committed_line_len, committed_line_phys: s.committed_line_phys, committed_discarding: s.committed_discarding, res: act,
      op_byte: byte, op_id: s.op_id, op_dir: s.op_dir,
      op_model: s.op_model, op_effort: s.op_effort, op_source: s.op_source,
      op_secs: s.op_secs, op_nanos: s.op_nanos, op_size: s.op_size,
      op_complete: s.complete, op_observed: s.observed },
  }

  action doSession(id: str, dir: str): bool = all {
    val s = st
    st' = {
      complete: s.complete, observed: s.observed, line_len: s.line_len,
      line_phys: s.line_phys, discarding: s.discarding, ctx: session_meta(s.ctx, id, dir),
      winner_secs: s.winner_secs, winner_nanos: s.winner_nanos, has_winner: s.has_winner,
      gen: s.gen, committed_complete: s.committed_complete, committed_observed: s.committed_observed,
      committed_ctx: s.committed_ctx, committed_winner_secs: s.committed_winner_secs, committed_winner_nanos: s.committed_winner_nanos,
      committed_has_winner: s.committed_has_winner, committed_gen: s.committed_gen,
      committed_line_len: s.committed_line_len, committed_line_phys: s.committed_line_phys, committed_discarding: s.committed_discarding, res: "Session",
      op_byte: s.op_byte, op_id: id, op_dir: dir,
      op_model: s.op_model, op_effort: s.op_effort, op_source: s.op_source,
      op_secs: s.op_secs, op_nanos: s.op_nanos, op_size: s.op_size,
      op_complete: s.op_complete, op_observed: s.op_observed },
  }

  action doTurn(model: str, effort: str): bool = all {
    val s = st
    st' = {
      complete: s.complete, observed: s.observed, line_len: s.line_len,
      line_phys: s.line_phys, discarding: s.discarding, ctx: turn_context(s.ctx, model, effort),
      winner_secs: s.winner_secs, winner_nanos: s.winner_nanos, has_winner: s.has_winner,
      gen: s.gen, committed_complete: s.committed_complete, committed_observed: s.committed_observed,
      committed_ctx: s.committed_ctx, committed_winner_secs: s.committed_winner_secs, committed_winner_nanos: s.committed_winner_nanos,
      committed_has_winner: s.committed_has_winner, committed_gen: s.committed_gen,
      committed_line_len: s.committed_line_len, committed_line_phys: s.committed_line_phys, committed_discarding: s.committed_discarding, res: "Turn",
      op_byte: s.op_byte, op_id: s.op_id, op_dir: s.op_dir,
      op_model: model, op_effort: effort, op_source: s.op_source,
      op_secs: s.op_secs, op_nanos: s.op_nanos, op_size: s.op_size,
      op_complete: s.op_complete, op_observed: s.op_observed },
  }

  action doCandidate(source: str, secs: int, nanos: int): bool =
    if (not(st.has_winner) or winner_replaced(source, st.winner_secs, st.winner_nanos, secs, nanos))
      all {
        val s = st
        st' = {
      complete: s.complete, observed: s.observed, line_len: s.line_len,
      line_phys: s.line_phys, discarding: s.discarding, ctx: s.ctx,
      winner_secs: secs, winner_nanos: nanos, has_winner: true,
      gen: s.gen, committed_complete: s.committed_complete, committed_observed: s.committed_observed,
      committed_ctx: s.committed_ctx, committed_winner_secs: s.committed_winner_secs, committed_winner_nanos: s.committed_winner_nanos,
      committed_has_winner: s.committed_has_winner, committed_gen: s.committed_gen,
      committed_line_len: s.committed_line_len, committed_line_phys: s.committed_line_phys, committed_discarding: s.committed_discarding, res: "Candidate",
      op_byte: s.op_byte, op_id: s.op_id, op_dir: s.op_dir,
      op_model: s.op_model, op_effort: s.op_effort, op_source: source,
      op_secs: secs, op_nanos: nanos, op_size: s.op_size,
      op_complete: s.op_complete, op_observed: s.op_observed },
      }
    else
      all {
        val s = st
        st' = {
      complete: s.complete, observed: s.observed, line_len: s.line_len,
      line_phys: s.line_phys, discarding: s.discarding, ctx: s.ctx,
      winner_secs: s.winner_secs, winner_nanos: s.winner_nanos, has_winner: s.has_winner,
      gen: s.gen, committed_complete: s.committed_complete, committed_observed: s.committed_observed,
      committed_ctx: s.committed_ctx, committed_winner_secs: s.committed_winner_secs, committed_winner_nanos: s.committed_winner_nanos,
      committed_has_winner: s.committed_has_winner, committed_gen: s.committed_gen,
      committed_line_len: s.committed_line_len, committed_line_phys: s.committed_line_phys, committed_discarding: s.committed_discarding, res: "CandidateIgnored",
      op_byte: s.op_byte, op_id: s.op_id, op_dir: s.op_dir,
      op_model: s.op_model, op_effort: s.op_effort, op_source: source,
      op_secs: secs, op_nanos: nanos, op_size: s.op_size,
      op_complete: s.op_complete, op_observed: s.op_observed },
      }

  action doPublish(): bool = all {
    st.gen < MAX_GEN,
    val s = st
    st' = {
      complete: s.complete, observed: s.observed, line_len: s.line_len,
      line_phys: s.line_phys, discarding: s.discarding, ctx: s.ctx,
      winner_secs: s.winner_secs, winner_nanos: s.winner_nanos, has_winner: s.has_winner,
      gen: s.gen + 1, committed_complete: s.complete, committed_observed: s.observed,
      committed_ctx: s.ctx, committed_winner_secs: s.winner_secs, committed_winner_nanos: s.winner_nanos,
      committed_has_winner: s.has_winner, committed_gen: s.gen + 1,
      committed_line_len: s.line_len, committed_line_phys: s.line_phys, committed_discarding: s.discarding, res: "Published",
      op_byte: s.op_byte, op_id: s.op_id, op_dir: s.op_dir,
      op_model: s.op_model, op_effort: s.op_effort, op_source: s.op_source,
      op_secs: s.op_secs, op_nanos: s.op_nanos, op_size: s.op_size,
      op_complete: s.op_complete, op_observed: s.op_observed },
  }

  action doRollback(): bool = all {
    val s = st
    st' = {
      complete: s.committed_complete, observed: s.committed_observed, line_len: s.committed_line_len,
      line_phys: s.committed_line_phys, discarding: s.committed_discarding, ctx: s.committed_ctx,
      winner_secs: s.committed_winner_secs, winner_nanos: s.committed_winner_nanos, has_winner: s.committed_has_winner,
      gen: s.gen, committed_complete: s.committed_complete, committed_observed: s.committed_observed,
      committed_ctx: s.committed_ctx, committed_winner_secs: s.committed_winner_secs, committed_winner_nanos: s.committed_winner_nanos,
      committed_has_winner: s.committed_has_winner, committed_gen: s.committed_gen,
      committed_line_len: s.committed_line_len, committed_line_phys: s.committed_line_phys, committed_discarding: s.committed_discarding, res: "Rollback",
      op_byte: s.op_byte, op_id: s.op_id, op_dir: s.op_dir,
      op_model: s.op_model, op_effort: s.op_effort, op_source: s.op_source,
      op_secs: s.op_secs, op_nanos: s.op_nanos, op_size: s.op_size,
      op_complete: s.op_complete, op_observed: s.op_observed },
  }

  action doOverflow(oc: int, oo: int): bool = all {
    oc > oo,
    checkpoint(true, true, true, true, oc, oo, oo, true) == "Rescan",
    val s = st
    st' = {
      complete: s.complete, observed: s.observed, line_len: s.line_len,
      line_phys: s.line_phys, discarding: s.discarding, ctx: s.ctx,
      winner_secs: s.winner_secs, winner_nanos: s.winner_nanos, has_winner: s.has_winner,
      gen: s.gen, committed_complete: s.committed_complete, committed_observed: s.committed_observed,
      committed_ctx: s.committed_ctx, committed_winner_secs: s.committed_winner_secs, committed_winner_nanos: s.committed_winner_nanos,
      committed_has_winner: s.committed_has_winner, committed_gen: s.committed_gen,
      committed_line_len: s.committed_line_len, committed_line_phys: s.committed_line_phys, committed_discarding: s.committed_discarding, res: "Overflow",
      op_byte: s.op_byte, op_id: s.op_id, op_dir: s.op_dir,
      op_model: s.op_model, op_effort: s.op_effort, op_source: s.op_source,
      op_secs: s.op_secs, op_nanos: s.op_nanos, op_size: oo,
      op_complete: oc, op_observed: oo },
  }

  action step = any {
    doReuse,
    doResume(st.observed + 2),
    doRescan(st.observed - 1),
    doFrame("a"),
    doFrame("\n"),
    doSession("s2", "/work"),
    doSession("", ""),
    doTurn("m", "high"),
    doTurn("", "low"),
    doCandidate("claude", 5, 0),
    doCandidate("claude", 2, 0),
    doCandidate("codex", 1, 0),
    doCandidate("antigravity", 1, 0),
    doPublish,
    doRollback,
    doOverflow(9, 5),
  }

  val offsetsOk = st.complete >= 0 and st.complete <= st.observed and
    st.committed_complete >= 0 and st.committed_complete <= st.committed_observed and
    st.observed <= MAX_OBSERVED and st.committed_observed <= MAX_OBSERVED and
    st.line_len >= 0 and st.line_phys >= 0 and
    st.committed_line_len >= 0 and st.committed_line_phys >= 0
  val genOk = st.committed_gen <= st.gen and st.gen <= MAX_GEN
  val sessionOk = st.ctx.session != "" and st.committed_ctx.session != ""
  val winnerOk = st.has_winner implies st.winner_nanos >= 0
  // NOTE: u64-max conservation cases live in boundaries_run (Rust simulator
  // only); TLC rejects integers above its native range, so `safe` keeps
  // only TLC-representable bounds.
  val recheckOk =
    recheck(true, 8, 8, true, false) == "Accept" and
    recheck(true, 8, 8, false, true) == "Changed" and
    recheck(false, 8, 8, true, true) == "Changed" and
    recheck(true, 8, 7, true, true) == "Changed" and
    recheck(true, 8, 9, true, false) == "Changed" and
    recheck(true, 8, 9, false, true) == "Verify_Tail" and
    recheck(false, 8, 9, true, true) == "Changed"
  val safe = offsetsOk and genOk and sessionOk and winnerOk and recheckOk and
    conservation(0, 0) and conservation(10, 3) and conservation(3, 10) and
    conservation(1000000, 999999) and uncached(1000000, 0) == 1000000 and
    checkpoint(true, true, true, true, 5, 8, 8, true) == "Reuse" and
    checkpoint(true, true, true, true, 5, 8, 9, true) == "Verify_Growth" and
    checkpoint(true, true, true, true, 5, 8, 7, true) == "Rescan" and
    checkpoint(true, true, true, true, 9, 8, 8, true) == "Rescan" and
    checkpoint(false, true, true, true, 0, 0, 0, true) == "Rescan" and
    frame_step(LINE_LIMIT, false, "x") == "Discard" and
    frame_step(LINE_LIMIT, true, "\n") == "Oversized" and
    frame_step(0, false, "\n") == "Complete" and
    session_meta(initCtx, "", "/a").model == "" and
    session_meta({ session: "stem", model: "m", effort: "high", directory: "" }, "", "/a").model == "m" and
    session_meta({ session: "stem", model: "m", effort: "high", directory: "" }, "s2", "/w").model == "" and
    turn_context(initCtx, "", "low") == initCtx and
    winner_replaced("claude", 5, 0, 4, 0) == false and
    winner_replaced("claude", 5, 0, 5, 0) == true and
    winner_replaced("codex", 99, 0, 0, 0) and
    winner_replaced("antigravity", 99, 0, 0, 0)

  run reuse_run =
    init.then(doReuse)
      .expect(st.res == "Reuse" and st.gen == 1 and st.committed_gen == 1)

  run resume_run =
    init.then(doFrame("a")).then(doFrame("\n")).then(doPublish).then(doResume(5))
      .expect(st.res == "Resume" and st.observed == 5 and st.complete == 2 and
        checkpoint(true, true, true, true, st.committed_complete, st.committed_observed, 5, true) == "Verify_Growth")

  run rescan_run =
    init.then(doFrame("a")).then(doFrame("\n")).then(doPublish).then(doRescan(1))
      .expect(st.res == "Rescan" and st.complete == 0 and st.observed == 1 and st.committed_complete == 2)

  run framing_run =
    init.then(doFrame("a")).then(doFrame("b")).then(doFrame("c")).then(doFrame("d")).then(doFrame("e"))
      .then(doFrame("\n")).then(doFrame("z")).then(doFrame("\n"))
      .expect(st.res == "Complete" and st.complete == 8 and st.observed == 8 and not(st.discarding))

  run session_reset_run =
    init.then(doTurn("m", "high")).then(doSession("s2", "/work"))
      .expect(st.ctx.session == "s2" and st.ctx.model == "" and st.ctx.effort == "" and st.ctx.directory == "/work")

  run correction_run =
    init.then(doCandidate("codex", 9, 0)).then(doCandidate("codex", 1, 0))
      .expect(st.has_winner and st.winner_secs == 1)

  run claude_older_ignored_run =
    init.then(doCandidate("claude", 9, 0)).then(doCandidate("claude", 1, 0))
      .expect(st.winner_secs == 9)

  run antigravity_backdated_run =
    init.then(doCandidate("antigravity", 9, 0)).then(doCandidate("antigravity", 1, 0))
      .expect(st.has_winner and st.winner_secs == 1)

  run publish_run =
    init.then(doFrame("a")).then(doFrame("\n")).then(doPublish)
      .expect(st.res == "Published" and st.gen == 1 and st.committed_gen == 1 and
        st.committed_complete == 2 and st.committed_observed == 2)

  run rollback_run =
    init.then(doFrame("a")).then(doFrame("\n")).then(doPublish)
      .then(doTurn("m", "high")).then(doFrame("a")).then(doRollback)
      .expect(st.gen == 1 and st.committed_gen == 1 and st.committed_complete == 2 and
        st.ctx.model == "" and st.complete == 2 and st.observed == 2)

  run pending_rollback_run =
    init.then(doFrame("a")).then(doPublish).then(doFrame("b")).then(doRollback)
      .expect(st.gen == 1 and st.committed_gen == 1 and st.committed_complete == 0 and
        st.committed_observed == 1 and st.committed_line_len == 1 and st.committed_line_phys == 1 and
        st.complete == 0 and st.observed == 1 and st.line_len == 1 and st.line_phys == 1 and
        not(st.discarding))

  run boundaries_run =
    init.then(doOverflow(9, 5))
      .expect(conservation(18446744073709551615, 18446744073709551615) and
        conservation(18446744073709551615, 0) and
        conservation(0, 18446744073709551615) and
        uncached(18446744073709551615, 0) == 18446744073709551615 and
        uncached(18446744073709551615, 18446744073709551615) == 0 and
        uncached(0, 18446744073709551615) == 0)

  run overflow_run =
    init.then(doOverflow(9, 5))
      .expect(st.res == "Overflow" and st.complete == 0 and st.observed == 0 and st.gen == 0 and
        checkpoint(true, true, true, true, 9, 5, 5, true) == "Rescan")

  // H4: attempt-private retry cache publishes nothing; a failed attempt is a
  // rollback and only the final commit changes committed state.
  run recheck_run =
    init.then(doFrame("a")).then(doFrame("\n")).then(doPublish).then(doRollback)
      .expect(recheck(true, 8, 8, true, false) == "Accept" and
        recheck(true, 8, 8, false, true) == "Changed" and
        recheck(false, 8, 8, true, true) == "Changed" and
        recheck(true, 8, 7, true, true) == "Changed" and
        recheck(true, 8, 9, true, false) == "Changed" and
        recheck(true, 8, 9, false, true) == "Verify_Tail" and
        recheck(false, 8, 9, true, true) == "Changed" and
        st.gen == 1 and st.committed_gen == 1)
}
