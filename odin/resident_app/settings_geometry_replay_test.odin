#+test
#+build darwin
package resident_app

// Replays the Quint witnesses of model/settings_geometry.qnt and the Lean
// vectors of proofs/SettingsGeometry.lean through production. check.py decodes
// the ITF traces into one line per state and runs this in its own stage.

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

@(private = "file")
replay_input :: proc(t: ^testing.T, variable: string) -> (lines: []string, ok: bool) {
	path := os.get_env_alloc(variable, context.temp_allocator)
	data, err := os.read_entire_file(path, context.temp_allocator)
	if !testing.expect(t, err == nil, fmt.tprintf("settings-geometry replay cannot read %s", variable)) { return }
	lines = strings.split_lines(strings.trim_space(string(data)), context.temp_allocator)
	return lines, true
}

@(private = "file")
replay_numbers :: proc(fields: []string, out: []int) -> bool {
	if len(fields) != len(out) { return false }
	for field, i in fields {
		n, ok := strconv.parse_int(field, 10)
		if !ok { return false }
		out[i] = n
	}
	return true
}

@(test)
settings_geometry_replay :: proc(t: ^testing.T) {
	when !#config(SETTINGS_GEOMETRY_REPLAY, false) { return }
	steps_lines, steps_ok := replay_input(t, "SETTINGS_GEOMETRY_STEPS")
	vector_lines, vectors_ok := replay_input(t, "SETTINGS_GEOMETRY_VECTORS")
	if !steps_ok || !vectors_ok { return }

	vectors := 0
	for line in vector_lines {
		if !strings.has_prefix(line, "V ") { continue }
		n: [5]int
		parts := strings.fields(line[2:], context.temp_allocator)
		if !testing.expect(t, replay_numbers(parts, n[:]), "bad vector line") { return }
		matched := settings_size_matches({f64(n[0]), f64(n[1])}, {f64(n[2]), f64(n[3])})
		testing.expect(t, matched == (n[4] != 0), fmt.tprintf("settings-geometry vector divergence: %s", line))
		vectors += 1
	}

	traces, steps, diverged := 0, 0, 0
	trace := ""
	step := 0
	r: ^Geometry_Rig
	close_rig :: proc(r: ^^Geometry_Rig) {
		if r^ == nil { return }
		geometry_close(r^)
		free(r^)
		r^ = nil
	}
	defer close_rig(&r)
	for line in steps_lines {
		fields := strings.fields(line, context.temp_allocator)
		if len(fields) == 2 && fields[0] == "trace" {
			close_rig(&r)
			trace, step = fields[1], 0
			traces += 1
			continue
		}
		n: [5]int
		if !testing.expect(t, len(fields) == 6 && replay_numbers(fields[1:], n[:]), "bad step line") { return }
		op := fields[0]
		usage_page, size := n[0] != 0, [2]f64{f64(n[1]), f64(n[2])}
		visible, delivered := n[3] != 0, n[4]
		got := 0
		if op == "init" {
			close_rig(&r)
			r = new(Geometry_Rig)
			if !geometry_open(t, r, usage_page) { return }
		} else {
			if !testing.expect(t, r != nil, "trace must start with init") { return }
			switch op {
			case "resize": geometry_resize(r, size)
			case "present": _ = geometry_present(t, r)
			case "pointer": geometry_tap(r)
			case "space": _ = geometry_key(r, VK_SPACE)
			case "draft": _ = geometry_key(r, VK_BACKSPACE)
			case "ax": testing.expect(t, geometry_ax_press(r), fmt.tprintf("settings-geometry divergence: trace %s step %d native press refused", trace, step))
			case "drain": got = geometry_drain(r)
			case:
				testing.expect(t, false, fmt.tprintf("unknown replay op %s", op))
				return
			}
		}
		if got != delivered || r.a.settings_visible != visible {
			diverged += 1
			testing.expect(t, false, fmt.tprintf("settings-geometry divergence: trace %s step %d op %s delivered=%d expected=%d visible=%v expected=%v", trace, step, op, got, delivered, r.a.settings_visible, visible))
		}
		step += 1
		steps += 1
	}
	testing.expect(t, traces > 0 && steps > traces && vectors > 0, "settings-geometry replay ran no evidence")
	if diverged == 0 {
		fmt.printfln("settings-geometry replay ok traces=%d steps=%d vectors=%d", traces, steps, vectors)
	}
}
