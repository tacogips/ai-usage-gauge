#+test
#+build darwin
package resident_app

// Headless scene transactions and hook inputs, without native presentation.
import "core:testing"
import ds "../dashboard_scene"
import dst "../dashboard_scene/state"
import win "gekko:window"

content_attempt :: proc(t: ^testing.T, sc: ^Scope) -> ^Attempt {
	r := prepare_attempt(sc, 1)
	testing.expect(t, r.ok)
	if !r.ok { return nil }
	sc.s.serial = 1
	sc.s.outstanding = 1
	sc.s.phase = .Live
	return sc.attempt
}

content_has_label :: proc(v: ds.View, want: string) -> bool {
	for label in v.labels {
		if label.text == want { return true }
	}
	return false
}

@(test)
content_transactions_preserve_scene_and_reject_invalid_source :: proc(t: ^testing.T) {
	f1 := fixture_make(1)
	defer fixture_destroy(&f1)
	f2 := fixture_make(2)
	defer fixture_destroy(&f2)
	sc := Scope{allocator = context.allocator, accepted = loading_snapshot()}
	a := content_attempt(t, &sc)
	if a == nil { return }
	defer release_attempt(&sc)
	scene := &a.sc
	loading := loading_snapshot()
	testing.expect_value(t, apply_content(a, &loading, sc.allocator), ds.Error.None)
	testing.expect(t, content_has_label(ds.view(scene), "Loading usage…"))
	bad_reason := Snapshot{content = .Error, reason = "bad\nreason"}
	testing.expect_value(t, apply_content(a, &bad_reason, sc.allocator), ds.Error.None)
	testing.expect(t, content_has_label(ds.view(scene), ds.DEFAULT_REASON))
	one := snapshot_for(f1, 1, 10)
	two := snapshot_for(f2, 2, 10)
	testing.expect_value(t, apply_content(a, &one, sc.allocator), ds.Error.None)
	v1, ok1 := ds.query_view(scene, .Days30, 0)
	testing.expect(t, ok1 && v1 != nil)
	if !ok1 || v1 == nil { return }
	total1 := v1.total.tokens
	testing.expect_value(t, apply_content(a, &two, sc.allocator), ds.Error.None)
	testing.expect(t, sc.attempt == a && &a.sc == scene)
	v2, ok2 := ds.query_view(scene, .Days30, 0)
	testing.expect(t, ok2 && v2 != nil)
	if !ok2 || v2 == nil { return }
	total2 := v2.total.tokens
	testing.expect(t, total1 != total2)
	invalid := two
	// A noncanonical budget amount is rejected without replacing the scene.
	invalid.tray.sample.spend = {mag=10,scale=1}
	testing.expect_value(t, apply_content(a, &invalid, sc.allocator), ds.Error.Malformed)
	invalid = two
	invalid.source.table.days = nil
	testing.expect(t, apply_content(a, &invalid, sc.allocator) != .None)
	v3, ok3 := ds.query_view(scene, .Days30, 0)
	testing.expect(t, ok3 && v3 != nil)
	if ok3 && v3 != nil { testing.expect_value(t, v3.total.tokens, total2) }
}

@(test)
hooks_route_keys_and_pointer_kinds :: proc(t: ^testing.T) {
	sc := Scope{allocator = context.allocator, accepted = loading_snapshot()}
	a := content_attempt(t, &sc)
	if a == nil { return }
	defer release_attempt(&sc)
	h := attempt_hooks()
	q := win.Key{kind = .Down, key_code = dst.KEY_Q, modifiers = {.Command}}
	q.is_repeat = true
	testing.expect(t, !h.key(nil, &a.host, q) && !a.mb.quit && !a.mb.changed)
	q.is_repeat = false
	testing.expect(t, h.key(nil, &a.host, q) && a.mb.quit)
	for kind in win.Pointer_Kind {
		h.pointer(nil, &a.host, win.Pointer{kind = kind, x = -100, y = -100})
	}
	testing.expect_value(t, a.mb.inputs, u64(8)) // two key-down events and six pointers
	testing.expect(t, !a.mb.fault && !a.mb.changed)
}
