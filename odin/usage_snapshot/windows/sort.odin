package usage_snapshot_windows

// Stable bottom-up merge sort over an index slice with a context comparator.
// Stability matters: grouping keeps input order inside a key, and the legacy
// allocation depends on caller order.

Index_Less :: #type proc(ctx: rawptr, a, b: int) -> bool

sort_indices :: proc(idx: []int, ctx: rawptr, less: Index_Less, allocator := context.allocator) -> Error {
	n := len(idx)
	if n < 2 {
		return .None
	}
	tmp, aerr := make([]int, n, allocator)
	if aerr != nil {
		return .AllocationFailure
	}
	defer delete(tmp, allocator)

	src := idx
	dst := tmp
	width := 1
	for width < n {
		i := 0
		for i < n {
			mid := min(i + width, n)
			hi := min(i + 2 * width, n)
			l := i
			r := mid
			o := i
			for l < mid && r < hi {
				if less(ctx, src[r], src[l]) {
					dst[o] = src[r]
					r += 1
				} else {
					dst[o] = src[l]
					l += 1
				}
				o += 1
			}
			for l < mid {
				dst[o] = src[l]
				l += 1
				o += 1
			}
			for r < hi {
				dst[o] = src[r]
				r += 1
				o += 1
			}
			i += 2 * width
		}
		src, dst = dst, src
		width *= 2
	}
	if raw_data(src) != raw_data(idx) {
		copy(idx, src)
	}
	return .None
}

// Identity index slice 0..n-1 from the allocator.
make_indices :: proc(n: int, allocator := context.allocator) -> ([]int, Error) {
	idx, aerr := make([]int, n, allocator)
	if aerr != nil {
		return nil, .AllocationFailure
	}
	for i in 0 ..< n {
		idx[i] = i
	}
	return idx, .None
}

@(private)
String_Ctx :: struct {
	items: []string,
}

string_index_less :: proc(ctx: rawptr, a, b: int) -> bool {
	c := cast(^String_Ctx)ctx
	return string_cmp(c.items[a], c.items[b]) < 0
}

// Sort strings in place by byte order (stable, so equal strings keep order).
sort_strings :: proc(items: []string, allocator := context.allocator) -> Error {
	n := len(items)
	if n < 2 {
		return .None
	}
	idx, err := make_indices(n, allocator)
	if err != .None {
		return err
	}
	defer delete(idx, allocator)
	ctx := String_Ctx{items = items}
	if e := sort_indices(idx, &ctx, string_index_less, allocator); e != .None {
		return e
	}
	copy_buf, aerr := make([]string, n, allocator)
	if aerr != nil {
		return .AllocationFailure
	}
	defer delete(copy_buf, allocator)
	for i in 0 ..< n {
		copy_buf[i] = items[idx[i]]
	}
	copy(items, copy_buf)
	return .None
}
