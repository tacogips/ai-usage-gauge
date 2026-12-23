#+test
#+build darwin
package resident_app

	import "core:time"
	import "core:math"
	import "base:runtime"
	import "base:intrinsics"
	import NS "core:sys/darwin/Foundation"
	import ObjC "core:sys/darwin/ObjectiveC"
	import win "gekko:window"
	import fx "gekko:window/fixture"
	import th "../tray_host"
	import pol "policy"

	Budget_Fixture_Event :: enum { Submitted, Timeout }
	Budget_Fixture_Driver :: proc(event: Budget_Fixture_Event, window: ^win.Window, panel: ^Settings_Panel, user: rawptr) -> bool
	Budget_Fixture_Result :: struct {
		window: win.Result,
		submitted, timed_out, prepared: bool,
		gpu: win.Gpu_Snapshot,
		visible, panel_active, fault, dirty: bool,
		candidate, draws, ticks, ready_ticks: u64,
		phase: int, quitting, usage_open: bool,
		quit_tick: u64, terminal, quit_source: int,
		closed_cleanup: bool,
		closed_mailbox_empty: bool,
	}
	Budget_Fixture_State :: struct {
		scope: Scope,
		timer: fx.Fixture,
		hooks: win.Hooks,
		driver: Budget_Fixture_Driver,
		user: rawptr,
		// Gekko calls the tick with the default context, so the test runner
		// logger is kept here or driver assertions would be silent.
		logger: runtime.Logger,
		start: time.Tick,
		submitted, timed_out, in_turn, timer_installed: bool,
		gpu: win.Gpu_Snapshot,
		visible, panel_active, fault, dirty: bool,
		candidate, draws, ticks, ready_ticks: u64,
		phase: int, quitting, usage_open: bool,
		quit_tick: u64, terminal, quit_source: int,
	}
	Budget_Fixture_Session :: struct {
		state: Budget_Fixture_State,
		prior_generation: u64,
		initialized: bool,
	}
	@(private = "file") budget_fixture_current: ^Budget_Fixture_State

	Budget_Fixture_AX_Id :: ^NS.Object

	// Walk the window's native accessibility tree, guarding against cycles.
	budget_fixture_ax_find :: proc(node: Budget_Fixture_AX_Id, name: cstring, seen: ^[256]Budget_Fixture_AX_Id, used: ^int) -> Budget_Fixture_AX_Id {
		if node == nil || used^ >= len(seen^) { return nil }
		for i in 0..<used^ { if seen^[i] == node { return nil } }
		seen^[used^] = node
		used^ += 1
		if intrinsics.objc_send(bool, node, "respondsToSelector:", ObjC.sel_registerName("accessibilityLabel")) {
			label := intrinsics.objc_send(Budget_Fixture_AX_Id, node, "accessibilityLabel")
			expected := intrinsics.objc_send(Budget_Fixture_AX_Id, Budget_Fixture_AX_Id(intrinsics.objc_find_class("NSString")), "stringWithUTF8String:", name)
			if label != nil && intrinsics.objc_send(bool, label, "isEqualToString:", expected) { return node }
		}
		if !intrinsics.objc_send(bool, node, "respondsToSelector:", ObjC.sel_registerName("accessibilityChildren")) { return nil }
		children := intrinsics.objc_send(Budget_Fixture_AX_Id, node, "accessibilityChildren")
		count := intrinsics.objc_send(uint, children, "count")
		for i in 0..<count {
			child := intrinsics.objc_send(Budget_Fixture_AX_Id, children, "objectAtIndex:", i)
			found := budget_fixture_ax_find(child, name, seen, used)
			if found != nil { return found }
		}
		return nil
	}

	budget_fixture_ax_control :: proc(name: cstring) -> Budget_Fixture_AX_Id {
		f := budget_fixture_current
		if f == nil || f.scope.attempt == nil { return nil }
		view := Budget_Fixture_AX_Id(win.native_view(f.scope.attempt.win))
		window := intrinsics.objc_send(Budget_Fixture_AX_Id, view, "window")
		seen: [256]Budget_Fixture_AX_Id
		used := 0
		return budget_fixture_ax_find(window, name, &seen, &used)
	}

	budget_fixture_ax_press :: proc(element: Budget_Fixture_AX_Id) -> bool {
		if element == nil { return false }
		return intrinsics.objc_send(bool, element, "accessibilityPerformPress")
	}

	budget_fixture_ax_retain :: proc(element: Budget_Fixture_AX_Id) -> Budget_Fixture_AX_Id {
		if element == nil { return nil }
		return intrinsics.objc_send(Budget_Fixture_AX_Id, element, "retain")
	}

	budget_fixture_ax_release :: proc(element: Budget_Fixture_AX_Id) {
		if element != nil { _ = intrinsics.objc_send(rawptr, element, "release") }
	}

	// Compare the native screen frame with the production control geometry.
	budget_fixture_ax_matches :: proc(element: Budget_Fixture_AX_Id, id: u8, checked, enabled: bool) -> bool {
		f := budget_fixture_current
		if element == nil || f == nil || f.scope.attempt == nil { return false }
		a := f.scope.attempt
		value := intrinsics.objc_send(Budget_Fixture_AX_Id, element, "accessibilityValue")
		if value == nil || intrinsics.objc_send(i32, value, "intValue") != i32(checked) || intrinsics.objc_send(bool, element, "isAccessibilityEnabled") != enabled { return false }
		view := Budget_Fixture_AX_Id(win.native_view(a.win))
		window := intrinsics.objc_send(Budget_Fixture_AX_Id, view, "window")
		bounds := intrinsics.objc_send(NS.Rect, view, "bounds")
		r := usage_bounds(id, a.settings_submitted_w, a.settings_submitted_h)
		y := f64(r.top)
		if !intrinsics.objc_send(bool, view, "isFlipped") { y = bounds.size.height - y - f64(r.height) }
		origin := NS.Point{bounds.origin.x + f64(r.left), bounds.origin.y + y}
		corner := NS.Point{origin.x + f64(r.width), origin.y + f64(r.height)}
		origin = intrinsics.objc_send(NS.Point, view, "convertPoint:toView:", origin, Budget_Fixture_AX_Id(nil))
		corner = intrinsics.objc_send(NS.Point, view, "convertPoint:toView:", corner, Budget_Fixture_AX_Id(nil))
		origin = intrinsics.objc_send(NS.Point, window, "convertPointToScreen:", origin)
		corner = intrinsics.objc_send(NS.Point, window, "convertPointToScreen:", corner)
		frame := intrinsics.objc_send(NS.Rect, element, "accessibilityFrame")
		// AppKit converts through screen coordinates in floating point; allow a
		// hundredth of a point for rounding without accepting displaced controls.
		return math.abs(frame.origin.x - origin.x) < 0.01 && math.abs(frame.origin.y - origin.y) < 0.01 && math.abs(frame.origin.x + frame.size.width - corner.x) < 0.01 && math.abs(frame.origin.y + frame.size.height - corner.y) < 0.01
	}

	budget_fixture_size :: proc() -> (f64, f64) {
		f := budget_fixture_current
		if f == nil || f.scope.attempt == nil { return 0, 0 }
		view := Budget_Fixture_AX_Id(win.native_view(f.scope.attempt.win))
		bounds := intrinsics.objc_send(NS.Rect, view, "bounds")
		return bounds.size.width, bounds.size.height
	}

	budget_fixture_width :: proc() -> f64 {
		f := budget_fixture_current
		if f == nil || f.scope.attempt == nil || !f.scope.attempt.settings_visible { return 0 }
		return f.scope.attempt.settings_submitted_w
	}

	// A cleared submitted panel must not be mistaken for a submitted frame.
	budget_fixture_has_submission :: proc() -> bool {
		f := budget_fixture_current
		return f != nil && f.scope.attempt != nil && f.scope.attempt.settings_visible
	}

	// Snapshot captured at the beginning of the current native fixture tick.
	budget_fixture_tick_state :: proc() -> (ticks, ready: u64, phase: int, visible, active, dirty, fault: bool) {
		f := budget_fixture_current
		if f == nil { return }
		return f.ticks, f.ready_ticks, f.phase, f.visible, f.panel_active, f.dirty, f.fault
	}

	// Restores only the logger. The allocators stay those of the caller.
	budget_fixture_drive :: proc(driver: Budget_Fixture_Driver, logger: runtime.Logger, event: Budget_Fixture_Event, window: ^win.Window, panel: ^Settings_Panel, user: rawptr) -> bool {
		context.logger = logger
		return driver(event, window, panel, user)
	}

	// Frame and input state printed with a failing fixture assertion.
	Budget_Fixture_Frame :: struct {
		live, published, submitted: [2]f64,
		metrics: win.Metrics,
		metrics_valid: bool,
		geometry, ax_generation: u64,
		visible, ax_visible: bool,
		candidate: u32,
		pending: int,
		gpu: win.Gpu_Snapshot,
	}

	budget_fixture_frame :: proc() -> (s: Budget_Fixture_Frame) {
		f := budget_fixture_current
		if f == nil || f.scope.attempt == nil { return }
		a := f.scope.attempt
		s.live[0], s.live[1] = budget_fixture_size()
		s.published = {a.settings_w, a.settings_h}
		s.submitted = {a.settings_submitted_w, a.settings_submitted_h}
		s.metrics, s.metrics_valid = win.current_metrics(a.win)
		s.geometry, s.ax_generation = a.settings_geometry, a.ax_generation
		s.visible, s.ax_visible = a.settings_visible, a.ax_visible
		s.candidate = a.settings_candidate.sequence
		s.pending = int(a.mb.panel_key_count)
		s.gpu = win.gpu_snapshot(a.win)
		return
	}

	// These helpers are available only in fixture builds. The click uses the
	// geometry of the last submitted frame and enters the ordinary hook path.
	budget_fixture_click :: proc(id: u8) -> bool {
		f := budget_fixture_current
		if f == nil { return false }
		a := f.scope.attempt
		if a == nil || !a.settings_visible || !a.settings_submitted_panel.usage_open { return false }
		r := usage_bounds(id, a.settings_submitted_w, a.settings_submitted_h)
		if r.width <= 0 || r.height <= 0 { return false }
		x, y := f64(r.left + r.width / 2), f64(r.top + r.height / 2)
		if usage_hit(true, a.settings_submitted_w, a.settings_submitted_h, x, y) != id { return false }
		f.hooks.pointer(a.win, &a.host, win.Pointer{kind = .Down, x = x, y = y})
		f.hooks.pointer(a.win, &a.host, win.Pointer{kind = .Up, x = x, y = y})
		return true
	}

	// Center of a control in the last submitted frame, in logical top-left
	// coordinates. The tab ids resolve against the submitted page: the Menu bar
	// tab on Budget & sources and the Budget & sources tab on Menu bar.
	budget_fixture_point :: proc(id: u8) -> (x, y: f64, ok: bool) {
		f := budget_fixture_current
		if f == nil || f.scope.attempt == nil { return }
		a := f.scope.attempt
		if !a.settings_visible { return }
		w, h := a.settings_submitted_w, a.settings_submitted_h
		open := a.settings_submitted_panel.usage_open
		r := usage_bounds(id, w, h)
		if id == USAGE_TAB && open { r = settings_tab(w, h, false) }
		if r.width <= 0 || r.height <= 0 { return }
		x, y = f64(r.left + r.width / 2), f64(r.top + r.height / 2)
		// General controls exist only on Budget & sources; usage cells only on Menu bar.
		if usage_hit(open, w, h, x, y) != id { return }
		return x, y, true
	}

	// Send one native mouse event at the submitted center of `id` through this
	// window's own NSWindow event path (no global input). A true result means
	// AppKit accepted the event, not that the host changed.
	budget_fixture_mouse :: proc(kind: win.Pointer_Kind, id: u8) -> bool {
		f := budget_fixture_current
		x, y, ok := budget_fixture_point(id)
		if f == nil || !ok { return false }
		return win.send_synthetic_mouse(f.scope.attempt.win, kind, x, y, through_window = true)
	}

	// Press and release on possibly different controls: the crossed gesture
	// that production must reject.
	budget_fixture_drag_between :: proc(down_id, up_id: u8) -> bool {
		return budget_fixture_mouse(.Down, down_id) && budget_fixture_mouse(.Up, up_id)
	}

	budget_fixture_tap :: proc(id: u8) -> bool {
		return budget_fixture_mouse(.Down, id) && budget_fixture_mouse(.Up, id)
	}

	// Make this fixture's own NSWindow key so AppKit's first-click policy does
	// not swallow the native press. Only the fixture window is touched; the
	// result reports whether it is key afterwards.
	budget_fixture_make_key :: proc() -> bool {
		f := budget_fixture_current
		if f == nil || f.scope.attempt == nil { return false }
		view := Budget_Fixture_AX_Id(win.native_view(f.scope.attempt.win))
		window := intrinsics.objc_send(Budget_Fixture_AX_Id, view, "window")
		if window == nil { return false }
		if !intrinsics.objc_send(bool, window, "isKeyWindow") {
			intrinsics.objc_send(nil, window, "makeKeyWindow")
		}
		return intrinsics.objc_send(bool, window, "isKeyWindow")
	}

	budget_fixture_pending_keys :: proc() -> int {
		f := budget_fixture_current
		if f == nil || f.scope.attempt == nil { return -1 }
		return int(f.scope.attempt.mb.panel_key_count)
	}

	// Run the configured production next callback with the resident mailbox.
	// A changed panel is invalidated and repainted by the ordinary host path.
	budget_fixture_next :: proc() -> bool {
		f := budget_fixture_current
		if f == nil || f.scope.cfg.next == nil { return false }
		do_next(&f.scope)
		if f.scope.s.quitting && f.quit_tick == 0 {
			f.quit_tick = f.ticks
			f.terminal = int(f.scope.s.terminal)
			f.quit_source = int(f.scope.s.quit_source)
		}
		return true
	}

	budget_fixture_set_next :: proc(next: proc(view: View, user: rawptr) -> Input, user: rawptr) -> bool {
		f := budget_fixture_current
		if f == nil { return false }
		f.scope.cfg.next = next
		f.scope.cfg.user = user
		return true
	}

	@(private = "file")
	budget_fixture_tick :: proc(user: rawptr, report: fx.Report) {
		f := (^Budget_Fixture_State)(user)
		if f.in_turn { return }
		a := f.scope.attempt
		f.ticks += 1
		// Capture the host at every tick, including an early driver failure.
		f.gpu = win.gpu_snapshot(a.win)
		f.visible, f.panel_active, f.fault, f.dirty = a.settings_visible, panel_active_now(a), a.mb.fault, a.settings_dirty
		f.candidate, f.draws = u64(a.settings_candidate.sequence), u64(a.mb.draws)
		f.phase, f.quitting, f.usage_open = int(f.scope.s.phase), f.scope.s.quitting, a.panel.usage_open
		if time.duration_seconds(time.tick_diff(f.start, time.tick_now())) > 20 {
			f.timed_out = true
			f.gpu = win.gpu_snapshot(a.win)
			f.visible, f.panel_active, f.fault, f.dirty = a.settings_visible, panel_active_now(a), a.mb.fault, a.settings_dirty
			f.candidate, f.draws = u64(a.settings_candidate.sequence), u64(a.mb.draws)
			f.phase, f.quitting, f.usage_open = int(f.scope.s.phase), f.scope.s.quitting, a.panel.usage_open
			if f.driver != nil { _ = budget_fixture_drive(f.driver, f.logger, .Timeout, a.win, &a.settings_submitted_panel, f.user) }
			win.request_close(a.win)
			return
		}
		gpu := win.gpu_snapshot(a.win)
		if gpu.submitted > 0 && gpu.settled && gpu.failed == 0 && (f.submitted || a.settings_visible || (a.settings_candidate.sequence != 0 && gpu.submitted >= a.settings_candidate.sequence)) {
			// The native window owns the running AppKit loop here. Pumping the
			// accessory loop from inside it is rejected; deliver the production
			// submission and source turn without nesting a second event pump.
			f.in_turn = true
			drain_hooks(&f.scope)
			if !f.scope.s.quitting {
				_ = settings_submitted(a)
				do_next(&f.scope)
			}
			f.in_turn = false
			{
				f.submitted = true
				f.ready_ticks += 1
				keep_running := f.driver != nil && budget_fixture_drive(f.driver, f.logger, .Submitted, a.win, &a.settings_submitted_panel, f.user)
				// Preserve the state after the driver, which can invalidate the
				// submitted panel or request a close during this same tick.
				f.gpu = win.gpu_snapshot(a.win)
				f.visible, f.panel_active, f.fault, f.dirty = a.settings_visible, panel_active_now(a), a.mb.fault, a.settings_dirty
				f.candidate, f.draws = u64(a.settings_candidate.sequence), u64(a.mb.draws)
				f.phase, f.quitting, f.usage_open = int(f.scope.s.phase), f.scope.s.quitting, a.panel.usage_open
				if !keep_running {
					win.request_close(a.win)
				}
			}
		}
	}
	@(private = "file")
	budget_fixture_resize :: proc(w: ^win.Window, user: rawptr, metrics: win.Metrics) {
		f := budget_fixture_current
		f.hooks.resize(w, user, metrics)
		if !f.timer_installed {
			f.timer_installed = fx.install_tick(&f.timer, w, budget_fixture_tick, f)
			if !f.timer_installed { win.request_close(w) }
		}
	}
	@(private = "file")
	budget_fixture_close :: proc(w: ^win.Window, user: rawptr, native: win.Native, reason: win.Reason) {
		f := budget_fixture_current
		_ = fx.close(&f.timer, w)
		f.hooks.close(w, user, native, reason)
	}
	budget_fixture_session_init :: proc(session: ^Budget_Fixture_Session, panel: Settings_Panel, generation: u64 = 1, usage_open := true, initial: ^Snapshot = nil) -> bool {
		if session == nil || session.initialized { return false }
		f := &session.state
		f.scope.allocator = context.allocator
		f.scope.host = new(th.Host, context.allocator)
		if f.scope.host == nil { return false }
		if th.init(f.scope.host, 1).outcome != .Ok {
			free(f.scope.host, context.allocator)
			f.scope.host = nil
			return false
		}
		session.initialized = true
		f.scope.s.initialized = true
		f.scope.s.phase = .Live
		f.scope.s.serial = generation
		if initial != nil {
			// Production startup: the initial snapshot goes through the same
			// admission and model update as ra.run, never a preset revision.
			offer(&f.scope, initial)
			if f.scope.s.accepted != initial.revision || !f.scope.have_accepted {
				session.initialized = false
				free(f.scope.host, context.allocator)
				f.scope.host = nil
				return false
			}
		} else {
			f.scope.accepted.content = .Loading
			f.scope.accepted.revision = 1
			f.scope.have_accepted = true
			f.scope.s.accepted = 1
		}
		f.scope.s.outstanding = generation
		f.scope.have_panel = true
		f.scope.panel_cur = panel
		f.scope.panel_cur.active = true
		f.scope.panel_cur.usage_open = usage_open
		return prepare_attempt(&f.scope, generation).ok
	}

	// The snapshot the resident application has really admitted, with the
	// revisions its policy accepted and applied. Read-only view for fixtures.
	budget_fixture_admitted :: proc(session: ^Budget_Fixture_Session) -> (accepted, applied: u64, snap: ^Snapshot, ok: bool) {
		if session == nil || !session.initialized { return }
		sc := &session.state.scope
		return sc.s.accepted, sc.s.applied, &sc.accepted, sc.have_accepted
	}

	budget_fixture_session_release :: proc(session: ^Budget_Fixture_Session) {
		if session == nil || !session.initialized { return }
		release_attempt(&session.state.scope)
		_ = th.invalidate(session.state.scope.host)
		free(session.state.scope.host, session.state.scope.allocator)
		session.state.scope.host = nil
		session.initialized = false
	}

	budget_fixture_attempt :: proc(session: ^Budget_Fixture_Session, driver: Budget_Fixture_Driver, user: rawptr) -> (result: Budget_Fixture_Result) {
		if session == nil || !session.initialized || session.state.scope.attempt == nil || budget_fixture_current != nil { return }
		f := &session.state
		generation := f.scope.attempt.serial
		result.prepared = true
		f.submitted, f.timed_out, f.in_turn, f.timer_installed = false, false, false, false
		f.ticks, f.ready_ticks, f.quit_tick = 0, 0, 0
		f.driver, f.user = driver, user
		f.logger = context.logger
		f.start = time.tick_now()
		f.hooks = attempt_hooks()
		hooks := f.hooks
		hooks.resize = budget_fixture_resize
		hooks.close = budget_fixture_close
		budget_fixture_current = f
		defer budget_fixture_current = nil
		result.window = win.run(win.Config{title = "Usage fixture", width = WINDOW_WIDTH, height = WINDOW_HEIGHT, nonactivating = true, appearance = dashboard_request()}, hooks, &f.scope.attempt.host)
		// Deliver only the close recorded by the production hook, with its real
		// mailbox, before the attempt is released.
		drain_hooks(&f.scope)
		a := f.scope.attempt
		result.closed_cleanup = a != nil && a.mb.closed && f.scope.closed_attempt == generation && f.scope.cfg.next != nil
		if result.closed_cleanup {
			result.closed_mailbox_empty = a.mb.panel_key_count == 0 && !a.mb.panel_overflow
			do_next(&f.scope)
			result.closed_cleanup = f.scope.closed_attempt == 0
		}
		result.submitted, result.timed_out = f.submitted, f.timed_out
		result.gpu = f.gpu
		result.visible, result.panel_active, result.fault, result.dirty = f.visible, f.panel_active, f.fault, f.dirty
		result.candidate, result.draws = f.candidate, f.draws
		result.ticks, result.ready_ticks = f.ticks, f.ready_ticks
		result.phase, result.quitting, result.usage_open = f.phase, f.quitting, f.usage_open
		result.quit_tick, result.terminal, result.quit_source = f.quit_tick, f.terminal, f.quit_source
		handle_ended(&f.scope, win.Resident_Event{phase = .Ended, attempt = generation, result = result.window})
		begin_idle(&f.scope, generation)
		session.prior_generation = generation
		return
	}

	budget_fixture_reopen :: proc(session: ^Budget_Fixture_Session, next: proc(view: View, user: rawptr) -> Input, next_user: rawptr, driver: Budget_Fixture_Driver, user: rawptr) -> (result: Budget_Fixture_Result) {
		if session == nil || !session.initialized || session.state.scope.attempt != nil || next == nil { return }
		sc := &session.state.scope
		sc.cfg.next, sc.cfg.user = next, next_user
		do_next(sc)
		e := feed(sc, pol.Input{op = .Decide})
		handle(sc, e, 0)
		request := answer(sc)
		if request.action != .Open || sc.attempt == nil {
			result.phase = int(sc.s.phase)
			result.quitting = sc.s.quitting
			result.terminal = int(sc.s.terminal)
			result.quit_source = int(sc.s.quit_source)
			return
		}
		handle(sc, feed(sc, pol.Input{op = .Live, attempt = sc.s.serial}), 0)
		return budget_fixture_attempt(session, driver, user)
	}

	budget_fixture_run :: proc(panel: Settings_Panel, driver: Budget_Fixture_Driver, user: rawptr, new_generation: u64 = 1) -> (result: Budget_Fixture_Result) {
		session: Budget_Fixture_Session
		defer budget_fixture_session_release(&session)
		if !budget_fixture_session_init(&session, panel, new_generation) { return }
		return budget_fixture_attempt(&session, driver, user)
	}
