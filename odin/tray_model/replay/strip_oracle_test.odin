#+build darwin
#+test
package main

import "core:testing"

@(test)
credit_masks_parse_and_differ :: proc(t: ^testing.T) {
	claude, cok := credit_mask(10)
	codex, xok := credit_mask(11)
	testing.expect(t, cok && xok)
	testing.expect(t, claude^ != codex^)
	_, other := credit_mask(3)
	testing.expect(t, !other)
}

@(test)
oracle_labels_credit_fractions_by_source :: proc(t: ^testing.T) {
	s: Strip_Oracle
	u: Inp
	u.ratio = u32(1) << 11
	u.used[10] = 10
	u.used[11] = 80
	strip_oracle_step(&s, Rec{tag = "Update", u = u, sel = u32(1) << 10}, "Ok")
	e := strip_expected(&s)
	testing.expect_value(t, e.count, 2)
	testing.expect_value(t, e.items[0].chart, 10)
	testing.expect_value(t, e.items[0].fraction, 0.1)
	testing.expect_value(t, e.items[1].chart, 11)
	testing.expect_value(t, e.items[1].fraction, 0.8)
	testing.expect_value(t, e.items[1].ratio, "80%")
	// Equal-width labels: only glyph and arc evidence separates the sources.
	testing.expect(t, glyph_rank('1') < glyph_rank('0') && glyph_rank('0') < glyph_rank('8'))
}
