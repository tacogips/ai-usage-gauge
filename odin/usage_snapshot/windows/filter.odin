package usage_snapshot_windows

// Directory filter semantics:
//   * an empty selector set accepts every row, including an absent directory;
//   * otherwise a row needs a present directory byte-equal to a selector;
//   * absent and present-but-empty are different values;
//   * duplicate selectors collapse and never multiply a cost.
// The set is a sorted, deduplicated copy searched by bisection.

DirSet :: struct {
	items:   []string, // sorted, unique; strings borrowed from the caller
	backing: []string, // the full allocation, released by dirset_destroy
}

dirset_build :: proc(selectors: []string, allocator := context.allocator) -> (DirSet, Error) {
	n := len(selectors)
	if n == 0 {
		return DirSet{}, .None
	}
	buf, aerr := make([]string, n, allocator)
	if aerr != nil {
		return DirSet{}, .AllocationFailure
	}
	copy(buf, selectors)
	if e := sort_strings(buf, allocator); e != .None {
		delete(buf, allocator)
		return DirSet{}, e
	}
	unique := 0
	for i in 0 ..< n {
		if i == 0 || buf[i] != buf[unique - 1] {
			buf[unique] = buf[i]
			unique += 1
		}
	}
	return DirSet{items = buf[:unique], backing = buf}, .None
}

dirset_destroy :: proc(s: ^DirSet, allocator := context.allocator) {
	if len(s.backing) > 0 {
		delete(s.backing, allocator)
	}
	s^ = DirSet{}
}

dir_matches :: proc(s: DirSet, directory: OptString) -> bool {
	if len(s.items) == 0 {
		return true
	}
	return dirset_contains(s, directory)
}

// Strict membership: a present directory byte-equal to a member. An empty set
// contains nothing.
dirset_contains :: proc(s: DirSet, directory: OptString) -> bool {
	if !directory.present {
		return false
	}
	lo := 0
	hi := len(s.items)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		c := string_cmp(s.items[mid], directory.value)
		if c == 0 {
			return true
		}
		if c < 0 {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return false
}

// Exact membership of an instant in [start, end), via the scalar kernel.
instant_in_window :: proc(t, start, end: Instant) -> bool {
	return in_half_open(t.secs, t.nanos, start.secs, start.nanos, end.secs, end.nanos)
}
