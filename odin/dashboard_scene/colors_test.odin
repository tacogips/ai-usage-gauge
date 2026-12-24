#+test
package dashboard_scene

import "core:testing"

@(private = "file")
PROBE :: Color{1, 0, 1, 1}

@(private = "file")
probe_fills :: proc(grouping: Grouping, rules: []Color_Rule, t: ^testing.T) -> (n: int) {
	s: Scene
	testing.expect_value(t, init_resident(&s, 960, 720, 1, context.allocator), Error.None)
	defer destroy(&s)
	f := fixture_make()
	defer fixture_destroy(&f)
	input := fixture_input(f)
	input.grouping = grouping
	input.colors = {models = rules}
	testing.expect_value(t, replace_source(&s, input), Error.None)
	for cmd in view(&s).commands {
		if cmd.color == PROBE { n += 1 }
	}
	return
}

@(test)
model_override_is_drawn_under_models_only :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	rules := [1]Color_Rule{{key = "m1", color = PROBE}}
	testing.expect(t, probe_fills(.Models, rules[:], t) > 0)
	testing.expect_value(t, probe_fills(.Agents, rules[:], t), 0)
	testing.expect_value(t, probe_fills(.Models, nil, t), 0)
}

@(test)
stable_model_colors_are_vendor_scoped_and_catalog_independent :: proc(t: ^testing.T) {
	opus := stable_series_color(.Models, "claude-opus-5-6")
	sonnet := stable_series_color(.Models, "claude-sonnet-5-6")
	codex := stable_series_color(.Models, "gpt-5.6-codex")
	gemini := stable_series_color(.Models, "gemini-4-neon")

	// Deterministic across calls (independent of catalog order or active filter).
	testing.expect_value(t, stable_series_color(.Models, "claude-opus-5-6"), opus)
	testing.expect_value(t, stable_series_color(.Models, "gpt-5.6-codex"), codex)

	// Vendor hue separation: Anthropic warm (R > B), OpenAI cool/mint (G > R), Gemini violet (B > G).
	testing.expect(t, opus[0] > opus[2])
	testing.expect(t, sonnet[0] > sonnet[2])
	testing.expect(t, opus != sonnet)
	testing.expect(t, codex[1] > codex[0])
	testing.expect(t, gemini[2] > gemini[1])
}
