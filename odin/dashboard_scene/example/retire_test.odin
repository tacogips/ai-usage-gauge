#+test
package main

import "core:testing"
import text "../../../vendor/gekko/text"

@(private = "file")
released: int

@(private = "file")
count_release :: proc(s: ^text.Sprite) {
	released += 1
	free(s)
}

@(private = "file")
add_n :: proc(t: ^testing.T, r: ^Retire, n: int) {
	testing.expect(t, retire_reserve(r, n))
	for _ in 0 ..< n {
		s := new(text.Sprite)
		testing.expect(t, retire_add(r, s))
	}
}

@(test)
test_retire_waits_for_settled :: proc(t: ^testing.T) {
	released = 0
	r: Retire
	retire_init(&r, count_release)
	add_n(t, &r, 3)
	testing.expect_value(t, retire_reclaim(&r, false), 0) // unsettled keeps every sprite
	testing.expect_value(t, released, 0)
	testing.expect_value(t, len(r.pending), 3)
	add_n(t, &r, 2)
	testing.expect_value(t, retire_reclaim(&r, true), 5) // settled releases all once
	testing.expect_value(t, released, 5)
	testing.expect_value(t, retire_reclaim(&r, true), 0)
	retire_close(&r)
}

@(test)
test_retire_close_releases_unsettled :: proc(t: ^testing.T) {
	released = 0
	r: Retire
	retire_init(&r, count_release)
	add_n(t, &r, 4)
	testing.expect_value(t, retire_reclaim(&r, false), 0)
	testing.expect_value(t, retire_close(&r), 4)
	testing.expect_value(t, released, 4)
	testing.expect_value(t, retire_close(&r), 0) // repeatable
}

@(test)
test_retire_bound_and_unreserved_add :: proc(t: ^testing.T) {
	released = 0
	r: Retire
	retire_init(&r, count_release)
	testing.expect(t, !retire_reserve(&r, MAX_RETIRED + 1))
	testing.expect(t, !retire_reserve(&r, -1))
	s := new(text.Sprite)
	defer free(s)
	testing.expect(t, !retire_add(&r, s)) // no reserved capacity
	retire_close(&r)
}
