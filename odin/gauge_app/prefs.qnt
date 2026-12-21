module prefs {
  // Two overrideable fields (refresh 30/60, budget 0/500) and two sources.
  // `disk` is the committed record; `live` is the running view, which also
  // carries explicit command-line values; `draft` is the unapplied form.
  var disk_r: int
  var disk_b: int
  var disk_src: Set[int]
  var live_r: int
  var live_b: int
  var live_src: Set[int]
  var cfg: Set[int]
  var draft_r: int
  var draft_b: int
  var touch_r: bool
  var touch_b: bool
  var epoch: int
  var published: int
  var busy: bool
  var op: str
  var frameSafe: bool

  val sources = Set(1, 2)
  val cfgs = Set(Set(1), Set(2), Set(1, 2))

  pure def resolve(saved: Set[int], configured: Set[int]): Set[int] = {
    val both = saved.intersect(configured)
    if (both == Set()) configured else both
  }

  action init = all {
    disk_r' = 60, disk_b' = 0, disk_src' = Set(1, 2),
    live_r' = 60, live_b' = 0, live_src' = Set(1, 2), cfg' = Set(1, 2),
    draft_r' = 60, draft_b' = 0, touch_r' = false, touch_b' = false,
    epoch' = 1, published' = 0, busy' = true,
    op' = "init", frameSafe' = true
  }

  action edit(fld: int, v: int): bool = all {
    disk_r' = disk_r, disk_b' = disk_b, disk_src' = disk_src,
    live_r' = live_r, live_b' = live_b, live_src' = live_src, cfg' = cfg,
    draft_r' = if (fld == 0) v else draft_r,
    draft_b' = if (fld == 1) v else draft_b,
    touch_r' = (touch_r or fld == 0),
    touch_b' = (touch_b or fld == 1),
    epoch' = epoch, published' = published, busy' = busy,
    op' = "edit", frameSafe' = true
  }

  // Apply merges only touched fields into disk and live. A failed save leaves
  // disk, live, draft, epoch and the worker exactly as they were.
  action apply(ok: bool): bool = {
    val nr = if (touch_r) draft_r else disk_r
    val nb = if (touch_b) draft_b else disk_b
    val lr = if (touch_r) draft_r else live_r
    val lb = if (touch_b) draft_b else live_b
    val query = touch_b and draft_b != live_b
    if (ok) all {
      disk_r' = nr, disk_b' = nb, disk_src' = disk_src,
      live_r' = lr, live_b' = lb, live_src' = live_src, cfg' = cfg,
      draft_r' = draft_r, draft_b' = draft_b, touch_r' = false, touch_b' = false,
      epoch' = if (query) epoch + 1 else epoch,
      published' = if (query) 0 else published,
      busy' = if (query) true else busy,
      op' = "apply",
      frameSafe' = all {
        not(touch_r) implies nr == disk_r,
        not(touch_b) implies nb == disk_b,
        not(touch_r) implies lr == live_r,
        not(touch_b) implies lb == live_b
      }
    } else all {
      disk_r' = disk_r, disk_b' = disk_b, disk_src' = disk_src,
      live_r' = live_r, live_b' = live_b, live_src' = live_src, cfg' = cfg,
      draft_r' = draft_r, draft_b' = draft_b, touch_r' = touch_r, touch_b' = touch_b,
      epoch' = epoch, published' = published, busy' = busy,
      op' = "failed", frameSafe' = true
    }
  }

  action discard = all {
    disk_r' = disk_r, disk_b' = disk_b, disk_src' = disk_src,
    live_r' = live_r, live_b' = live_b, live_src' = live_src, cfg' = cfg,
    draft_r' = disk_r, draft_b' = disk_b, touch_r' = false, touch_b' = false,
    epoch' = epoch, published' = published, busy' = busy,
    op' = "discard", frameSafe' = true
  }

  // Relaunch with optional explicit command-line values and a possibly
  // different configured source set. The record is untouched; the live view
  // is the saved baseline plus only the supplied overrides.
  action restart(cliR: bool, vr: int, cliB: bool, vb: int, configured: Set[int]): bool = all {
    disk_r' = disk_r, disk_b' = disk_b, disk_src' = disk_src,
    live_r' = if (cliR) vr else disk_r,
    live_b' = if (cliB) vb else disk_b,
    live_src' = resolve(disk_src, configured), cfg' = configured,
    draft_r' = if (cliR) vr else disk_r,
    draft_b' = if (cliB) vb else disk_b,
    touch_r' = false, touch_b' = false,
    epoch' = 1, published' = 0, busy' = true,
    op' = "restart", frameSafe' = true
  }

  // Source edit saves the chosen bits (a subset of configured), never the
  // intersected view, so unrelated saved bits are not discarded silently.
  action editSources(nsrc: Set[int]): bool = all {
    nsrc.subseteq(cfg), nsrc != Set(),
    disk_r' = disk_r, disk_b' = disk_b, disk_src' = nsrc,
    live_r' = live_r, live_b' = live_b, live_src' = nsrc, cfg' = cfg,
    draft_r' = draft_r, draft_b' = draft_b, touch_r' = touch_r, touch_b' = touch_b,
    epoch' = epoch + 1, published' = 0, busy' = true,
    op' = "sources", frameSafe' = true
  }

  // A completion publishes only for the current epoch; stale ones are inert.
  action complete(job: int): bool = {
    val current = busy and job == epoch
    all {
      disk_r' = disk_r, disk_b' = disk_b, disk_src' = disk_src,
      live_r' = live_r, live_b' = live_b, live_src' = live_src, cfg' = cfg,
      draft_r' = draft_r, draft_b' = draft_b, touch_r' = touch_r, touch_b' = touch_b,
      epoch' = epoch,
      published' = if (current) epoch else published,
      busy' = if (current) false else busy,
      op' = "complete",
      frameSafe' = true
    }
  }

  action stepEdit = {
    nondet f = Set(0, 1).oneOf()
    nondet v = Set(0, 1).oneOf()
    edit(f, if (f == 0) (if (v == 0) 30 else 60) else (if (v == 0) 0 else 500))
  }
  action stepApply = {
    nondet ok = Set(true, false).oneOf()
    apply(ok)
  }
  action stepRestart = {
    nondet cr = Set(true, false).oneOf()
    nondet cb = Set(true, false).oneOf()
    nondet c = cfgs.oneOf()
    restart(cr, 30, cb, 500, c)
  }
  action stepSources = {
    nondet n = cfgs.oneOf()
    editSources(n)
  }
  action stepComplete = {
    nondet j = Set(1, 2, 3).oneOf()
    complete(j)
  }
  action step = any { stepEdit, stepApply, discard, stepRestart, stepSources, stepComplete }

  val safe = all {
    disk_r == 30 or disk_r == 60,
    disk_b == 0 or disk_b == 500,
    disk_src != Set() and disk_src.subseteq(sources),
    live_src != Set() and live_src.subseteq(cfg),
    published <= epoch,
    frameSafe
  }

  run commitTest = init.then(edit(0, 30)).then(apply(false)).then(all {
    assert(disk_r == 60 and touch_r and live_r == 60),
    apply(true)
  }).then(all {
    assert(disk_r == 30 and live_r == 30 and not(touch_r)),
    restart(true, 60, false, 0, Set(1, 2))
  }).expect(disk_r == 30 and live_r == 60)

  run discardTest = init.then(edit(1, 500)).then(discard).then(apply(true))
    .expect(disk_b == 0 and live_b == 0)

  run sourceChangeTest = init.then(editSources(Set(2))).then(restart(false, 60, false, 0, Set(1)))
    .expect(disk_src == Set(2) and live_src == Set(1))
}

module prefs_bounded {
  import prefs.* from "./prefs"
  var depth: int
  action boundedInit = all { init, depth' = 0 }
  action boundedStep = all { depth < 6, step, depth' = depth + 1 }
  val boundedSafe = safe and depth >= 0 and depth <= 6
}
