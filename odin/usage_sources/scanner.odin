package usage_sources

// File I/O, stat checkpointing, recheck verification, and refresh orchestration.

import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"

@(private)
bytes_equal :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) { return false }
	for i in 0..<len(a) { if a[i] != b[i] { return false } }
	return true
}

// Read exactly to end from the current position. Returns UnexpectedEOF on a
// zero read before end (handled by caller loop).
@(private)
read_exact_into :: proc(f: ^os.File, buf: []u8) -> (int, Error) {
	got := 0
	for got < len(buf) {
		n, err := os.read(f, buf[got:])
		// core:os reports end-of-file as err == .EOF with n == 0.
		if err == .EOF { return got, .UnexpectedEOF }
		if err != nil { return got, .IO }
		if n == 0 { return got, .UnexpectedEOF }
		got += n
	}
	return got, .None
}

// st_dev is a signed 32-bit value on Darwin/OpenBSD and core:os sign-extends
// it into u64. Every snapshot source is zero-extended at the native width so
// identical devices always compare equal and the high bit never leaks.
@(private)
normalize_device :: proc(d: u64) -> u64 {
	when ODIN_OS == .Darwin || ODIN_OS == .OpenBSD {
		return u64(u32(d))
	} else {
		return d
	}
}

@(private)
snapshot_of :: proc(info: os.File_Info) -> stat_snapshot {
	// core:os creation_time is st_birthtimespec (btime), not the status
	// change time. It is never trusted as ctime: with_path_ctime overlays
	// the real (st_mtim, st_ctim) from the by-path POSIX adapter and
	// propagates allocation failure, which forces a rescan instead of a
	// silent reuse.
	return stat_snapshot{
		device = normalize_device(info.device), size = u64(info.size), inode = info.inode,
		mtime = info.modification_time, ctime = info.modification_time,
		is_regular = info.type == .Regular,
		reliable = info.inode != 0 && info.device != 0,
	}
}

// fstat through the scanner allocator (never context.temp_allocator); the
// cloned fullpath is released here. core:os reports btime as ctime, so the
// real (st_mtim, st_ctim) stamp is NOT taken from this snapshot: every
// caller immediately overlays it via with_path_ctime, which propagates
// .AllocationFailure instead of silently downgrading reliability. The
// post-read caller compares only device/inode/size/mtime from this fd
// snapshot, whose mtime comes from the same st_mtim source.
@(private)
fd_snapshot :: proc(s: ^Scanner, fh: ^os.File) -> (stat_snapshot, Error) {
	when ODIN_OS == .Darwin || ODIN_OS == .Linux || ODIN_OS == .FreeBSD || ODIN_OS == .NetBSD || ODIN_OS == .OpenBSD {
		return fd_snapshot_posix(fh)
	} else {
	info, ferr := os.fstat(fh, s.allocator)
	if ferr != nil {
		if ferr == .Out_Of_Memory { return {}, .AllocationFailure }
		return {}, .IO
	}
	defer if info.fullpath != "" { delete(info.fullpath, s.allocator) }
	if info.size < 0 { return {}, .InvalidInput }
	return snapshot_of(info), .None
	}
}

// Overlay the by-path POSIX stamp (real ctime) onto an fd snapshot. The
// by-path stat must still resolve to the same (device, inode); otherwise
// the path was replaced under the open file and the caller sees .Changed.
@(private)
with_path_ctime :: proc(s: ^Scanner, snap: stat_snapshot, path: string) -> (stat_snapshot, Error) {
	ps, pe := path_snapshot(path, s.allocator)
	if pe != .None { return snap, pe }
	if ps.device != snap.device || ps.inode != snap.inode { return snap, .Changed }
	out := snap
	out.ctime = ps.ctime
	out.mtime = ps.mtime
	out.reliable = out.reliable && ps.reliable
	return out, .None
}

// Seek to `offset` and read exactly len(expected) bytes (looping over
// short positive reads via read_exact_into), reporting whether they equal
// `expected`. Used for Verify_Growth boundary, pending and discard-sample
// checks; bytes read are returned for FileReport accounting. A mismatch
// is (false, n, .None); EOF before len(expected) is .UnexpectedEOF.
@(private)
verify_region :: proc(fh: ^os.File, buf: []u8, offset: u64, expected: []u8) -> (bool, int, Error) {
	if len(expected) > len(buf) { return false, 0, .InvalidInput }
	if se := seek_u64(fh, offset); se != .None { return false, 0, se }
	n, re := read_exact_into(fh, buf[:len(expected)])
	if re != .None { return false, n, re }
	return bytes_equal(buf[:len(expected)], expected), n, .None
}

@(private)
seek_u64 :: proc(fh: ^os.File, off: u64) -> Error {
	if off > u64(max(i64)) { return .Overflow }
	if _, se := os.seek(fh, i64(off), .Start); se != nil { return .IO }
	return .None
}

@(private)
binding_matches :: proc(f: ^file_state, loc: Location, cov: Coverage) -> bool {
	return f.source == loc.source && f.content_epoch == loc.content_epoch &&
		f.conversation == loc.conversation && f.has_workspace == loc.has_workspace &&
		(!f.has_workspace || f.workspace == loc.workspace) &&
		f.has_since == cov.has_since && (!cov.has_since || f.since == cov.since) &&
		f.zone_id == cov.zone_id
}

// Retained state for a canonical path: the attempt-private retry cache first,
// then the published bank.
@(private)
find_prev :: proc(s: ^Scanner, canonical: string) -> (prev: ^file_state, from_cache: bool, idx: int) {
	for &pf, i in s.retry.files {
		if pf.canonical != "" && pf.canonical == canonical { return &pf, true, i }
	}
	for &pf, i in s.current.files {
		if pf.canonical == canonical { return &pf, false, i }
	}
	return nil, false, -1
}

@(private)
sat_sub :: proc(a, b: u64) -> u64 { return a - b if a >= b else 0 }

// Release a retry-cache entry and its accounting (borrowed entries only drop
// their alias).
@(private)
retry_drop :: proc(s: ^Scanner, idx: int) {
	f := &s.retry.files[idx]
	s.retry.variable = sat_sub(s.retry.variable, file_var_bytes(f))
	s.retry.file_cap = sat_sub(s.retry.file_cap, file_cap_bytes(f))
	s.retry.entries = sat_sub(s.retry.entries, u64(len(f.locals)))
	free_file_state(f, s.allocator)
}

// Move a retry-cache entry into the in-progress file without cloning. The
// total live bytes are unchanged by a move, so only bookkeeping transfers.
@(private)
retry_take :: proc(s: ^Scanner, b: ^bank, idx: int, dst: ^file_state) -> Error {
	f := &s.retry.files[idx]
	vb := file_var_bytes(f)
	entries := u64(len(f.locals))
	// Fail closed before mutating either bank: a move must not push the
	// staged bank past its configured limits.
	if vb > s.limits.max_bank_variable_bytes || b.variable > s.limits.max_bank_variable_bytes - vb ||
	   entries > s.limits.max_local_entries || b.entries > s.limits.max_local_entries - entries {
		return .LimitExceeded
	}
	s.retry.variable = sat_sub(s.retry.variable, vb)
	s.retry.file_cap = sat_sub(s.retry.file_cap, file_cap_bytes(f))
	s.retry.entries = sat_sub(s.retry.entries, u64(len(f.locals)))
	dst^ = f^
	f^ = {}
	b.variable += vb
	b.entries += entries
	return .None
}

@(private)
decide_checkpoint :: proc(prev: ^file_state, snap: stat_snapshot, loc: Location, cov: Coverage) -> CheckpointDecision {
	return checkpoint_decision(CheckpointInput{
		present = true, binding_matches = binding_matches(prev, loc, cov),
		metadata_reliable = prev.reliable && snap.reliable,
		identity_matches = prev.device == snap.device && prev.inode == snap.inode,
		complete = prev.complete, observed = prev.observed, size = snap.size,
		stamps_match = prev.mtime == snap.mtime && prev.ctime == snap.ctime,
	})
}

// Post-read acceptance decision (H4), pure so the model and its replay can
// exercise it directly. Equal size requires matching stamps; replacement or
// shrink is always .Changed; strict growth is .Changed unless the host opted
// the file in as append-only, in which case the retained tail must still be
// verified against the disk (.Verify_Tail).
RecheckDecision :: enum { Accept, Changed, Verify_Tail }
RecheckInput :: struct {
	same_file:    bool,
	old_size:     u64,
	new_size:     u64,
	stamps_match: bool,
	eligible:     bool,
}

recheck_decision :: proc(x: RecheckInput) -> RecheckDecision {
	if !x.same_file || x.new_size < x.old_size { return .Changed }
	if x.new_size == x.old_size {
		if x.stamps_match { return .Accept }
		return .Changed
	}
	if x.eligible { return .Verify_Tail }
	return .Changed
}

@(private)
path_stamp_equal :: proc(p, snap: stat_snapshot) -> bool {
	return p.device == snap.device && p.inode == snap.inode && p.size == snap.size &&
		p.mtime == snap.mtime && p.ctime == snap.ctime
}

// Post-read acceptance (H4). Equal size keeps the full fd + path stamp check.
// Replacement or shrink is always .Changed. Strict growth is accepted ONLY for
// a file the host declared append-only, with the same (device, inode) at fd
// and path, and the retained boundary and pending/discard-sample bytes still
// matching on disk. Unqualified growth is rejected even when tail bytes match,
// because a matching tail cannot certify an unchanged interior. The recorded
// observed size stays the scanned size; the grown suffix is read next refresh.
@(private)
recheck_after_read :: proc(s: ^Scanner, fh: ^os.File, res: resolved_file, snap: stat_snapshot,
                           st: ^file_state, boundary_read: ^u64) -> Error {
	a := s.allocator
	psnap, pe := path_snapshot(res.canonical, a)
	if pe == .AllocationFailure { return .AllocationFailure }
	if pe != .None { return .Changed }
	if fh == nil {
		// Stat-first reuse never opened the file; the path must be unchanged.
		if !path_stamp_equal(psnap, snap) { return .Changed }
		return .None
	}
	snap2, fe := fd_snapshot(s, fh)
	if fe != .None { return fe }
	switch recheck_decision(RecheckInput{
		same_file = snap2.device == snap.device && snap2.inode == snap.inode,
		old_size = snap.size, new_size = snap2.size,
		stamps_match = snap2.mtime == snap.mtime && path_stamp_equal(psnap, snap),
		eligible = res.loc.append_only_eligible,
	}) {
	case .Accept: return .None
	case .Changed: return .Changed
	case .Verify_Tail:
	}
	if psnap.device != snap.device || psnap.inode != snap.inode || psnap.size <= snap.size { return .Changed }
	bn := st.boundary_count
	if bn > 0 {
		tmp: [256]u8
		ok, n, re := verify_region(fh, tmp[:], st.complete - u64(bn), st.boundary[:bn])
		boundary_read^ += u64(n)
		if re != .None { return re }
		if !ok { return .Changed }
	}
	if st.discarding {
		sn := st.sample_count
		if sn > 0 {
			tmp: [256]u8
			ok, n, re := verify_region(fh, tmp[:], st.observed - u64(sn), st.sample[:sn])
			boundary_read^ += u64(n)
			if re != .None { return re }
			if !ok { return .Changed }
		}
	} else if len(st.pending) > 0 {
		ok, n, re := verify_region(fh, s.line, st.complete, transmute([]u8)st.pending)
		boundary_read^ += u64(n)
		if re != .None { return re }
		if !ok { return .Changed }
	}
	return .None
}

// Process one already-resolved file into staging. stop checks happen here.
// Decisions are stat-first: an unchanged file (.Reuse) is never opened, and
// its retained state is borrowed (shallow alias of s.current, or moved out of
// the private retry cache) instead of cloned. A borrowed file keeps
// borrowed_from set until commit, so a failure anywhere leaves s.current
// untouched.
@(private)
process_file :: proc(s: ^Scanner, b: ^bank, res: resolved_file, cov: Coverage, stop: Stop) -> Error {
	a := s.allocator
	prev, from_cache, prev_idx := find_prev(s, res.canonical)
	decision := CheckpointDecision.Rescan
	if prev != nil { decision = decide_checkpoint(prev, res.snap, res.loc, cov) }

	new_state: file_state
	s.active = &new_state
	defer s.active = nil
	fh: ^os.File
	defer if fh != nil { os.close(fh) }

	// A deferred row became eligible, or the stored one no longer is: only
	// reading the file again gives the same winner as a cold scan. Decided
	// before the open below, because an unchanged file is otherwise never opened.
	requote := prev != nil && s.quota_bounded &&
		(prev.quota_deferred && quota_admissible(prev.quota_deferred_at, s.quota_now) ||
		 quota_present(prev.quota) && !quota_admissible(prev.quota.at.secs, s.quota_now))
	if requote { decision = .Rescan }

	snap := res.snap
	if decision != .Reuse {
		// Open the resolved canonical path once (never the raw caller path a
		// second time). Non-blocking so a FIFO cannot stall the scan; the
		// regular-file check rejects non-regular inputs as InvalidInput.
		oerr: os.Error
		fh, oerr = os.open(res.canonical, {.Read, .Non_Blocking})
		if oerr != nil || fh == nil { fh = nil; return .IO }
		snap0, fe := fd_snapshot(s, fh)
		if fe != .None { return fe }
		if !snap0.is_regular { return .InvalidInput }
		pe: Error
		snap, pe = with_path_ctime(s, snap0, res.canonical)
		if pe == .AllocationFailure { return .AllocationFailure }
		if pe != .None { return .Changed }
		if snap.device != res.snap.device || snap.inode != res.snap.inode { return .Changed }
		if prev != nil && !requote { decision = decide_checkpoint(prev, snap, res.loc, cov) }
	}

	old_complete: u64
	boundary_read: u64
	payload_read: u64
	prev_complete, prev_observed: u64
	if prev != nil {
		old_complete = prev.complete
		prev_complete, prev_observed = prev.complete, prev.observed
	}
	e: Error

	reuse := false
	resume := false
	if decision == .Reuse {
		reuse = true
	} else if decision == .Verify_Growth {
		// Verify saved boundary, then pending (or discard sample).
		bn := prev.boundary_count
		if bn > 0 {
			tmp: [256]u8
			ok, n, re := verify_region(fh, tmp[:], prev.complete - u64(bn), prev.boundary[:bn])
			boundary_read += u64(n)
			if re != .None { return re }
			if !ok { decision = .Rescan }
		}
		if decision == .Verify_Growth && !prev.discarding && len(prev.pending) > 0 {
			// Reuse the single line buffer; no fresh heap allocation.
			ok, n, re := verify_region(fh, s.line, prev.complete, transmute([]u8)prev.pending)
			boundary_read += u64(n)
			if re != .None { return re }
			if !ok { decision = .Rescan }
		}
		if decision == .Verify_Growth && prev.discarding {
			sn := prev.sample_count
			if sn > 0 {
				tmp2: [256]u8
				ok, n, re := verify_region(fh, tmp2[:], prev.observed - u64(sn), prev.sample[:sn])
				boundary_read += u64(n)
				if re != .None { return re }
				if !ok { decision = .Rescan }
			}
		}
		if decision == .Verify_Growth { resume = true }
	}

	if reuse {
		if from_cache {
			if te := retry_take(s, b, prev_idx, &new_state); te != .None { return te }
		} else {
			// Zero-clone: alias the published heap. Ownership transfers only
			// at the commit swap, so any later failure leaves s.current whole.
			entries := u64(len(prev.locals))
			if entries > s.limits.max_local_entries || b.entries > s.limits.max_local_entries - entries { return .LimitExceeded }
			vb := file_var_bytes(prev)
			if re := bank_reserve_var(s, b, vb); re != .None { return re }
			new_state = prev^
			new_state.borrowed_from = prev_idx + 1
			b.entries += u64(len(prev.locals))
		}
	} else if resume {
		if ce := copy_file_state(s, b, prev, &new_state); ce != .None { return ce }
		if from_cache { retry_drop(s, prev_idx) }
	} else {
		if from_cache { retry_drop(s, prev_idx) }
		new_state.locals.allocator = a
		new_state.index.allocator = a
		if new_state.canonical, e = clone_str(s, b, res.canonical); e != .None { return e }
		if new_state.conversation, e = clone_str(s, b, res.loc.conversation); e != .None { free_file_state(&new_state, a); return e }
		if res.loc.has_workspace {
			if new_state.workspace, e = clone_str(s, b, res.loc.workspace); e != .None { free_file_state(&new_state, a); return e }
		}
		if new_state.zone_id, e = clone_str(s, b, cov.zone_id); e != .None { free_file_state(&new_state, a); return e }
		new_state.source = res.loc.source
		new_state.content_epoch = res.loc.content_epoch
		new_state.has_workspace = res.loc.has_workspace
		new_state.since = cov.since
		new_state.has_since = cov.has_since
		new_state.complete = 0
		if res.loc.source == .Codex {
			stem := filename_stem(res.canonical)
			if new_state.ctx.session, e = clone_str(s, b, stem); e != .None { free_file_state(&new_state, a); return e }
		}
	}

	if !reuse {
		framer := LineFramer{buffer = s.line}
		start: u64
		if resume {
			framer_restore(&framer, new_state.sample, new_state.sample_count, new_state.pending, new_state.discarding, len(s.line))
			new_state.complete = prev_complete
			start = prev_observed
			// pending bytes are retained in state; will be replaced at end.
			if e2 := bank_reserve_var(s, b, 0); e2 != .None { free_file_state(&new_state, a); return e2 }
			// Release the copied pending accounting; refill at end.
			if len(new_state.pending) > 0 { b.variable -= u64(len(new_state.pending)) }
			delete(new_state.pending, a)
			new_state.pending = ""
		}
		if se := seek_u64(fh, start); se != .None { free_file_state(&new_state, a); return se }
		end := snap.size
		pos := start
		for pos < end {
			if stop_requested(s, stop) { free_file_state(&new_state, a); return .Cancelled }
			want := int(min(u64(len(s.chunk)), end - pos))
			n, rerr := os.read(fh, s.chunk[:want])
			if rerr == .EOF { free_file_state(&new_state, a); return .UnexpectedEOF }
			if rerr != nil { free_file_state(&new_state, a); return .IO }
			if n == 0 { free_file_state(&new_state, a); return .UnexpectedEOF }
			payload_read += u64(n)
			bi := 0
			for bi < n {
				if k := framer_span(&framer, s.chunk[bi:n]); k > 0 {
					bi += k
					pos += u64(k)
					continue
				}
				action, row := framer_byte(&framer, s.chunk[bi])
				bi += 1
				pos += 1
				switch action {
				case .Append, .Discard:
				case .Complete:
					new_state.complete = pos
					sn := framer_sample(&framer, new_state.boundary[:])
					new_state.boundary_count = sn
					line_str := string(row)
					if json_blank_line(line_str) {
						new_state.counts.blank += 1
					} else if prowe := process_row(s, b, &new_state, line_str, cov); prowe != .None {
						free_file_state(&new_state, a); return prowe
					}
					if stop_requested(s, stop) { free_file_state(&new_state, a); return .Cancelled }
				case .Oversized:
					new_state.complete = pos
					sn := framer_sample(&framer, new_state.boundary[:])
					new_state.boundary_count = sn
					new_state.counts.oversized += 1
				}
			}
		}
		new_state.observed = end
		// Persist framing tail.
		sn2 := framer_sample(&framer, new_state.sample[:])
		new_state.sample_count = sn2
		new_state.discarding = framer.state.discarding
		if !framer.state.discarding {
			pend := framer.buffer[:int(framer.state.length)]
			if len(pend) > 0 {
				cp, ce2 := clone_str(s, b, string(pend))
				if ce2 != .None { free_file_state(&new_state, a); return ce2 }
				new_state.pending = cp
			}
		}
	}

	new_state.device = snap.device
	new_state.inode = snap.inode
	new_state.mtime = snap.mtime
	new_state.ctime = snap.ctime
	new_state.reliable = snap.reliable
	if reuse { new_state.observed = snap.size }

	// Recheck opened identity and path binding before acceptance (see
	// recheck_after_read): detects unlink, atomic rename replacement and
	// interior rewrites while the file was open, including on the reuse path.
	if re := recheck_after_read(s, fh, res, snap, &new_state, &boundary_read); re != .None {
		free_file_state(&new_state, a); return re
	}
	if fh != nil {
		cerr := os.close(fh)
		fh = nil
		if cerr != nil { free_file_state(&new_state, a); return .IO }
	}

	s.active = nil
	if append(&b.files, new_state) == 0 { free_file_state(&new_state, a); return .AllocationFailure }
	staged := &b.files[len(b.files)-1]
	b.file_cap += file_cap_bytes(staged)
	tail := TailState.Empty
	if staged.discarding { tail = .Discarding } else if len(staged.pending) > 0 { tail = .Pending }
	step := ScanStep.Rescan
	if reuse { step = .Reuse } else if resume { step = .Resume }
	rep := FileReport{
		path = staged.canonical, source = staged.source, step = step, tail_state = tail,
		old_complete_offset = old_complete, new_complete_offset = staged.complete,
		observed_size = staged.observed, boundary_bytes_read = boundary_read,
		payload_bytes_read = payload_read, counts = staged.counts,
		local_unique = u64(len(staged.locals)),
	}
	if append(&b.reports, rep) == 0 { return .AllocationFailure }
	return .None
}

@(private)
event_less_final :: proc(a, b: Event) -> bool {
	if a.timestamp.secs != b.timestamp.secs { return a.timestamp.secs < b.timestamp.secs }
	if a.timestamp.nanos != b.timestamp.nanos { return a.timestamp.nanos < b.timestamp.nanos }
	if a.source != b.source { return int(a.source) < int(b.source) }
	if a.session_id != b.session_id { return a.session_id < b.session_id }
	if a.request_id != b.request_id { return a.request_id < b.request_id }
	return a.message_id < b.message_id
}

// Compact merge record: sorting moves 8 bytes instead of a 224-byte
// global_ref or an Event by value. Fields are looked up through the bank.
@(private)
ref_rec :: struct { fi, li: u32 }

@(private)
ref_event :: proc(b: ^bank, r: ref_rec) -> ^Event { return &b.files[r.fi].locals[r.li].ev }

@(private)
ref_less :: proc(x, y: ref_rec, data: rawptr) -> bool {
	b := (^bank)(data)
	a, c := ref_event(b, x), ref_event(b, y)
	if a.source != c.source { return int(a.source) < int(c.source) }
	if a.session_id != c.session_id { return a.session_id < c.session_id }
	if a.request_id != c.request_id { return a.request_id < c.request_id }
	if a.message_id != c.message_id { return a.message_id < c.message_id }
	if x.fi != y.fi { return x.fi < y.fi }
	return b.files[x.fi].locals[x.li].seq < b.files[y.fi].locals[y.li].seq
}

@(private)
ref_final_less :: proc(x, y: ref_rec, data: rawptr) -> bool {
	b := (^bank)(data)
	return event_less_final(ref_event(b, x)^, ref_event(b, y)^)
}

@(private)
clean_abs_utf8 :: proc(s: string) -> bool {
	if !utf8.valid_string(s) { return false }
	for c in transmute([]u8)s { if c == 0 { return false } }
	return true
}

@(private)
valid_location_shape :: proc(loc: Location) -> bool {
	if len(loc.path) == 0 || !os.is_absolute_path(loc.path) { return false }
	if !clean_abs_utf8(loc.path) { return false }
	switch loc.source {
	case .Claude, .Codex, .Antigravity:
	case:
		return false
	}
	// A workspace string without has_workspace is stray metadata for every
	// source and must be rejected, never cloned into retained state.
	if !loc.has_workspace && len(loc.workspace) > 0 { return false }
	if loc.source == .Antigravity {
		if len(loc.conversation) == 0 || !clean_abs_utf8(loc.conversation) { return false }
		if loc.has_workspace {
			if len(loc.workspace) == 0 || !os.is_absolute_path(loc.workspace) { return false }
			if !clean_abs_utf8(loc.workspace) { return false }
		}
	} else {
		if len(loc.conversation) > 0 || loc.has_workspace { return false }
	}
	return true
}

// Move completed staged files into the attempt-private retry cache after a
// .Changed failure. Bookkeeping is recomputed from the files themselves (the
// failed file's partial reservation is not part of any file). Nothing is
// published; the cache is freed on every exit of refresh.
@(private)
retry_absorb :: proc(s: ^Scanner) -> Error {
	a := s.allocator
	st := &s.staging
	for i in 0..<len(st.files) {
		f := &st.files[i]
		s.retry.variable += file_var_bytes(f)
		s.retry.file_cap += file_cap_bytes(f)
		s.retry.entries += u64(len(f.locals))
		if append(&s.retry.files, f^) == 0 {
			// Remaining staged files are still owned by staging.
			s.retry.variable = sat_sub(s.retry.variable, file_var_bytes(f))
			s.retry.file_cap = sat_sub(s.retry.file_cap, file_cap_bytes(f))
			s.retry.entries = sat_sub(s.retry.entries, u64(len(f.locals)))
			free_bank(st, a)
			return .AllocationFailure
		}
		f^ = {}
	}
	if st.files != nil { delete(st.files) }
	if st.reports != nil { delete(st.reports) }
	st^ = {}
	st.files.allocator = a
	st.reports.allocator = a
	return .None
}

// Resolve every location to its canonical path and stat identity. Each file is
// stat-bound here once (no open/close: the path stat supplies the real ctime);
// process_file opens only files that actually need reading.
@(private)
resolve_locations :: proc(s: ^Scanner, files: []Location, resolved: ^[dynamic]resolved_file) -> Error {
	a := s.allocator
	for loc in files {
		info, serr := os.stat(loc.path, a)
		if serr == .Out_Of_Memory { return .AllocationFailure }
		if serr != nil { return .IO }
		canon_full := info.fullpath
		info.fullpath = ""
		if info.type != .Regular { delete(canon_full, a); return .InvalidInput }
		ps, pe := path_snapshot(canon_full, a)
		if pe == .AllocationFailure { delete(canon_full, a); return .AllocationFailure }
		if pe != .None { delete(canon_full, a); return .Changed }
		if !ps.is_regular { delete(canon_full, a); return .InvalidInput }
		if ps.device != normalize_device(info.device) || ps.inode != info.inode || ps.size != u64(info.size) {
			delete(canon_full, a)
			return .Changed
		}
		// Duplicate canonical paths and symlink/hard-link aliases (same
		// device and inode) would count one file twice.
		for r in resolved {
			if r.canonical == canon_full ||
			   (ps.reliable && r.snap.reliable && r.snap.device == ps.device && r.snap.inode == ps.inode) {
				delete(canon_full, a); return .InvalidInput
			}
		}
		if append(resolved, resolved_file{loc = loc, canonical = canon_full, snap = ps}) == 0 {
			delete(canon_full, a)
			return .AllocationFailure
		}
	}
	slice.sort_by(resolved[:], proc(a, b: resolved_file) -> bool { return a.canonical < b.canonical })
	return .None
}

// One complete refresh attempt. Every failure frees staging EXCEPT .Changed
// from process_file, which is left for the caller to absorb into the retry
// cache. The commit swap is the only place s.current changes.
@(private)
refresh_attempt :: proc(s: ^Scanner, files: []Location, coverage: Coverage, stop: Stop) -> Error {
	a := s.allocator
	{
		live := total_live_bytes(s)
		need := u64(len(files)) * u64(size_of(resolved_file))
		if live > s.limits.max_total_bytes || need > s.limits.max_total_bytes - live {
			return .LimitExceeded
		}
	}
	resolved: [dynamic]resolved_file
	resolved.allocator = a
	defer delete(resolved)
	defer for r in resolved { if r.canonical != "" { delete(r.canonical, a) } }
	if re := resolve_locations(s, files, &resolved); re != .None { return re }

	// Fresh staging bank (previous staging should be empty).
	free_bank(&s.staging, a)
	s.staging.files.allocator = a
	s.staging.reports.allocator = a
	b := &s.staging

	for r in resolved {
		if stop_requested(s, stop) { free_bank(b, a); return .Cancelled }
		if pe := process_file(s, b, r, coverage, stop); pe != .None {
			if pe != .Changed { free_bank(b, a) }
			return pe
		}
	}

	// Fast path: when every resolved file reused s.current in identical order,
	// the merged & sorted events slice is mathematically unchanged. Skip
	// ref/winner sorting and allocation; move s.current.events at commit.
	all_reused := s.has_snapshot && len(b.files) == len(s.current.files)
	if all_reused {
		for &f, fi in b.files {
			if f.borrowed_from != fi + 1 {
				all_reused = false
				break
			}
		}
	}

	if !all_reused {
		// Merge local winners. Temporary merge arrays are charged against
		// max_total_bytes alongside every bank before they are allocated: compact
		// refs (<= entries), compact winners (<= entries) and the events slice.
		total_entries: u64
		for &f in b.files { total_entries += u64(len(f.locals)) }
		merge_bytes := total_entries * u64(2 * size_of(ref_rec) + size_of(Event))
		{
			live := total_live_bytes(s)
			if live > s.limits.max_total_bytes || merge_bytes > s.limits.max_total_bytes - live {
				free_bank(b, a); return .LimitExceeded
			}
		}
		refs: [dynamic]ref_rec
		refs.allocator = a
		if reserve(&refs, int(total_entries)) != nil { free_bank(b, a); return .AllocationFailure }
		for fi in 0..<len(b.files) {
			for li in 0..<len(b.files[fi].locals) {
				append(&refs, ref_rec{fi = u32(fi), li = u32(li)})
			}
		}
		slice.sort_by_with_data(refs[:], ref_less, b)
		winners: [dynamic]ref_rec
		winners.allocator = a
		if reserve(&winners, len(refs)) != nil { delete(refs); free_bank(b, a); return .AllocationFailure }
		i := 0
		for i < len(refs) {
			j := i + 1
			best := refs[i]
			for j < len(refs) && same_identity(ref_event(b, refs[j])^, ref_event(b, refs[i])^) {
				if stop_requested(s, stop) { delete(winners); delete(refs); free_bank(b, a); return .Cancelled }
				if winner_replaced(ref_event(b, refs[j]).source, ref_event(b, best).timestamp, ref_event(b, refs[j]).timestamp) {
					best = refs[j]
				}
				j += 1
			}
			append(&winners, best)
			i = j
		}
		delete(refs)
		slice.sort_by_with_data(winners[:], ref_final_less, b)
		evs: []Event
		if len(winners) > 0 {
			err: mem.Allocator_Error
			evs, err = make([]Event, len(winners), a)
			if err != nil { delete(winners); free_bank(b, a); return .AllocationFailure }
			for w, k in winners { evs[k] = ref_event(b, w)^ }
		}
		delete(winners)
		b.events = evs
	}

	if stop_requested(s, stop) { free_bank(b, a); return .Cancelled }

	zc := s.zone_id
	zone_cloned := false
	if !all_reused || s.zone_id != coverage.zone_id {
		live := total_live_bytes(s)
		need := u64(len(coverage.zone_id))
		if live > s.limits.max_total_bytes || need > s.limits.max_total_bytes - live {
			free_bank(b, a); return .LimitExceeded
		}
		zerr: mem.Allocator_Error
		zc, zerr = strings.clone(coverage.zone_id, a)
		if zerr != nil { free_bank(b, a); return .AllocationFailure }
		zone_cloned = true
	}

	// Commit: no failure is possible past this point. Borrowed (.Reuse) files
	// move their heap from the old bank to the new one; the old bank then
	// frees only what was not moved.
	for &f in b.files {
		if f.borrowed_from > 0 {
			s.current.files[f.borrowed_from-1].moved = true
			f.borrowed_from = 0
		}
	}
	if all_reused {
		b.events = s.current.events
		s.current.events = nil
	}
	old := s.current
	s.current = s.staging
	s.staging = {}
	s.staging.files.allocator = a
	s.staging.reports.allocator = a
	free_bank(&old, a)
	s.generation += 1
	if !all_reused { s.content_generation += 1 }
	if zone_cloned {
		if s.zone_id != "" { delete(s.zone_id, a) }
		s.zone_id = zc
	}
	s.has_since = coverage.has_since
	s.since = coverage.since
	s.has_snapshot = true
	return .None
}

// Refresh the published snapshot. A .Changed observation (a file moved under
// the scan) is retried up to max_changed_retries times; completed files are
// kept in an attempt-private cache, revalidated before reuse, and never
// published. The published snapshot changes only by the final atomic commit.
refresh :: proc(s: ^Scanner, files: []Location, coverage: Coverage, stop: Stop = {}, max_changed_retries: u32 = 0) -> Error {
	if !s.initialized { return .InvalidState }
	if u64(len(files)) > s.limits.max_files { return .LimitExceeded }
	if s.generation == max(u64) { return .Overflow }
	if len(coverage.zone_id) == 0 || !utf8.valid_string(coverage.zone_id) { return .InvalidInput }
	if coverage.has_since && coverage.since.nanos >= 1_000_000_000 { return .InvalidInput }
	for loc in files { if !valid_location_shape(loc) { return .InvalidInput } }
	if stop_requested(s, stop) { return .Cancelled }

	a := s.allocator
	defer { free_bank(&s.retry, a); s.active = nil }
	for attempt: u32 = 0;; attempt += 1 {
		err := refresh_attempt(s, files, coverage, stop)
		if err != .Changed || attempt >= max_changed_retries {
			if err == .Changed { free_bank(&s.staging, a) }
			return err
		}
		if stop_requested(s, stop) { free_bank(&s.staging, a); return .Cancelled }
		if ae := retry_absorb(s); ae != .None { return ae }
	}
}
