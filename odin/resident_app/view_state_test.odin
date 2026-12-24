#+test
#+build darwin
package resident_app

import "core:testing"
import ds "../dashboard_scene"

@(private = "file")
applied_provider :: proc(t: ^testing.T, snap: ^Snapshot, saved: View_State) -> (provider: i64, last_key_index: i64) {
	sc: Scope
	sc.view_state = saved
	a := Attempt{scope = &sc, serial = 1}
	if !testing.expect_value(t, ds.init_resident(&a.sc, 960, 720, 1), ds.Error.None) { return }
	defer ds.destroy(&a.sc)
	testing.expect_value(t, apply_content(&a, snap, context.allocator), ds.Error.None)
	// The saved key is only ever changed by a user action.
	testing.expect_value(t, sc.view_state, saved)
	return ds.observe(&a.sc).state.provider, i64(len(ds.catalog(&a.sc)))
}

@(test)
saved_provider_is_restored_and_a_missing_key_kept :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	f := fixture_make(1)
	defer fixture_destroy(&f)
	snap := snapshot_for(f, 1, 25)

	sc: Scope
	a := Attempt{scope = &sc, serial = 1}
	if !testing.expect_value(t, ds.init_resident(&a.sc, 960, 720, 1), ds.Error.None) { return }
	defer ds.destroy(&a.sc)
	if !testing.expect_value(t, apply_content(&a, &snap, context.allocator), ds.Error.None) { return }
	cat := ds.catalog(&a.sc)
	if !testing.expect(t, len(cat) > 0) { return }

	saved: View_State
	set_view_key(&saved, .Agents, cat[0])
	got, _ := applied_provider(t, &snap, saved)
	testing.expect_value(t, got, i64(1))

	set_view_key(&saved, .Agents, "no-such-provider")
	missing, _ := applied_provider(t, &snap, saved)
	testing.expect_value(t, missing, i64(0))

	// A key saved for another grouping is not applied.
	set_view_key(&saved, .Models, cat[0])
	other, _ := applied_provider(t, &snap, saved)
	testing.expect_value(t, other, i64(0))
}
