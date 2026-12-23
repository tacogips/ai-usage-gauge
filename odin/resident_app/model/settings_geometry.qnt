// Resize, publication and input delivery for the Settings window. The published
// size changes only when a frame is presented. The live size changes first.
module settings_geometry {
  type Extent = { w: int, h: int }

  pure val LARGE: Extent = { w: 960, h: 720 }
  // OTHER is reserved in TLA+, so TLC cannot parse it as a definition name.
  pure val ENLARGED: Extent = { w: 1040, h: 760 }
  pure val NARROW: Extent = { w: 299, h: 720 }
  pure val SHORT: Extent = { w: 960, h: 319 }
  pure val EXTENTS: Set[Extent] = Set(LARGE, ENLARGED, NARROW, SHORT)
  pure val MAX_QUEUED = 3

  pure def usable(extent: Extent): bool = and { extent.w >= 300, extent.h >= 320 }

  var usagePage: bool
  var published: Extent
  var live: Extent
  var visible: bool
  var queued: int
  var delivered: int
  var op: str

  val matched: bool = published == live

  action start(page: bool): bool = all {
    usagePage' = page,
    published' = LARGE,
    live' = LARGE,
    visible' = false,
    queued' = 0,
    delivered' = 0,
    op' = "init",
  }
  action usageInit = start(true)
  action generalInit = start(false)
  // TLC conversion rejects an init that shares an action with other callers,
  // so the initial assignments are repeated here instead of calling start.
  action init = {
    nondet page = Set(true, false).oneOf()
    all {
      usagePage' = page,
      published' = LARGE,
      live' = LARGE,
      visible' = false,
      queued' = 0,
      delivered' = 0,
      op' = "init",
    }
  }

  action resizeWindow(extent: Extent): bool = all {
    live' = extent,
    delivered' = 0,
    op' = "resize",
    usagePage' = usagePage,
    published' = published,
    visible' = visible,
    queued' = queued,
  }

  // One frame cycle and its promotion. A new size revokes before it submits.
  action presentFrame = all {
    published' = live,
    visible' = true,
    queued' = if (matched) queued else 0,
    delivered' = 0,
    op' = "present",
    usagePage' = usagePage,
    live' = live,
  }

  // An input hook observes the sizes and then accepts or rejects the input.
  action observeInput(name: str, accepted: bool): bool = all {
    visible' = and { visible, matched },
    queued' = if (not(matched)) 0 else if (accepted and queued < MAX_QUEUED) queued + 1 else queued,
    delivered' = 0,
    op' = name,
    usagePage' = usagePage,
    published' = published,
    live' = live,
  }

  action pointerPress = all {
    usagePage,
    observeInput("pointer", and { matched, visible, usable(published) }),
  }
  action spacePress = all {
    usagePage,
    observeInput("space", and { matched, visible, usable(published) }),
  }
  action draftEdit = all {
    not(usagePage),
    observeInput("draft", and { matched, usable(published) }),
  }

  // A native press waits in the bridge and observes nothing until it is drained.
  action axPress = all {
    usagePage,
    visible,
    usable(published),
    queued < MAX_QUEUED,
    queued' = queued + 1,
    delivered' = 0,
    op' = "ax",
    usagePage' = usagePage,
    published' = published,
    live' = live,
    visible' = visible,
  }

  action drainInput = all {
    delivered' = if (matched) queued else 0,
    queued' = 0,
    visible' = and { visible, matched },
    op' = "drain",
    usagePage' = usagePage,
    published' = published,
    live' = live,
  }

  action resizeAny = {
    nondet extent = EXTENTS.oneOf()
    resizeWindow(extent)
  }

  action step = any {
    resizeAny,
    presentFrame,
    pointerPress,
    spacePress,
    draftEdit,
    axPress,
    drainInput,
  }

  val safe = and {
    delivered > 0 implies and { matched, usable(published) },
    queued > 0 implies usable(published),
    and { op == "drain", not(matched) } implies and { delivered == 0, not(visible) },
    and { op == "pointer", not(matched) } implies and { queued == 0, not(visible) },
  }

  run drainBeforePublishTest = usageInit
    .then(presentFrame)
    .then(axPress)
    .then(resizeWindow(NARROW))
    .then(drainInput)
    .expect(and { delivered == 0, queued == 0, not(visible), safe })

  run pointerKeyBeforeResizeTest = usageInit
    .then(presentFrame)
    .then(pointerPress)
    .then(spacePress)
    .then(resizeWindow(SHORT))
    .then(drainInput)
    .expect(and { delivered == 0, queued == 0, not(visible), safe })

  run draftBeforeResizeTest = generalInit
    .then(presentFrame)
    .then(draftEdit)
    .then(resizeWindow(ENLARGED))
    .then(draftEdit)
    .expect(queued == 0)
    .then(drainInput)
    .expect(and { delivered == 0, safe })

  run recoveryAfterEnlargeTest = usageInit
    .then(presentFrame)
    .then(axPress)
    .then(resizeWindow(NARROW))
    .then(drainInput)
    .then(presentFrame)
    .then(pointerPress)
    .then(drainInput)
    .expect(delivered == 0)
    .then(resizeWindow(LARGE))
    .then(presentFrame)
    .then(drainInput)
    .expect(delivered == 0)
    .then(axPress)
    .then(drainInput)
    .expect(and { delivered == 1, safe })

  run identicalRepaintKeepsPressTest = usageInit
    .then(presentFrame)
    .then(axPress)
    .then(presentFrame)
    .then(drainInput)
    .expect(and { delivered == 1, visible, safe })

  run awayAndBackTest = usageInit
    .then(presentFrame)
    .then(axPress)
    .then(resizeWindow(NARROW))
    .then(resizeWindow(LARGE))
    .then(drainInput)
    .expect(and { delivered == 1, visible, safe })
}
