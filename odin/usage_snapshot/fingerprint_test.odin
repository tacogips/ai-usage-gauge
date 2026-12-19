#+test
package usage_snapshot

import "core:testing"

@(test)
test_rate_book_fingerprint_covers_revision_entries_fallback_agy :: proc(t: ^testing.T) {
	base := RateBook{revision = 1}
	f1 := rate_book_fingerprint(base)
	// deterministic
	testing.expect(t, rate_book_fingerprint(base) == f1)
	// revision is covered (M5 kill: dropping the revision mix fails here)
	testing.expect(t, rate_book_fingerprint(RateBook{revision = 2}) != f1)
	// caller entries are covered
	with_entry := RateBook{revision = 1, entries = []RateEntry{{model = "x", input = 1, output = 2}}}
	testing.expect(t, rate_book_fingerprint(with_entry) != f1)
	changed := RateBook{revision = 1, entries = []RateEntry{{model = "x", input = 1, output = 3}}}
	testing.expect(t, rate_book_fingerprint(changed) != rate_book_fingerprint(with_entry))
	// optional lane presence differs from explicit zero absence shape
	zero_lane := RateBook{revision = 1, entries = []RateEntry{{model = "x", input = 1, output = 2, has_read = true, read = 0}}}
	testing.expect(t, rate_book_fingerprint(zero_lane) != rate_book_fingerprint(with_entry))
}
