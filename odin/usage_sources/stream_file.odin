#+build darwin
package usage_sources

// Streaming single-file JSONL usage scanner for full-directory incremental
// caching. Streams files of arbitrary size (including 500+ MB Codex rollouts)
// in constant 64 KiB read chunks, reusing the verified decode_claude,
// decode_codex, and decode_antigravity parsers.

import "core:mem"
import "core:strings"
import "core:sync"
import p "core:sys/posix"

STREAM_READ_CHUNK :: 64 * 1024
STREAM_MAX_LINE   :: 512 * 1024

Stream_Event :: struct {
	timestamp_secs: i64,
	source:         Source,
	model:          string,
	directory:      string,
	effort:         string,
	input:          u64,
	output:         u64,
	cache_creation: u64,
	cache_read:     u64,
	cache_5m:       u64,
	cache_1h:       u64,
}

// In-memory resume cursor for append-only Codex JSONL files so active
// multi-hundred-MB rollouts only parse newly appended tail bytes.
Codex_Resume :: struct {
	valid:      bool,
	offset:     i64,
	has_prev:   bool,
	prev_total: [5]u64,
	model_buf:  [128]u8,
	model_len:  u8,
	dir_buf:    [256]u8,
	dir_len:    u16,
	effort_buf: [32]u8,
	effort_len: u8,
}

@(private = "file")
stream_stopped :: proc(stop: ^u32) -> bool {
	return stop != nil && sync.atomic_load(stop) != 0
}

// Fast pre-filter before full JSON validation so multi-hundred-MB session files
// skip non-usage tool-output lines at memory bandwidth speed.
@(private = "file")
line_may_match :: proc(src: Source, line: string) -> bool {
	switch src {
	case .Claude:
		return strings.contains(line, "\"assistant\"") && strings.contains(line, "\"usage\"")
	case .Codex:
		return strings.contains(line, "token_count") || strings.contains(line, "turn_context") || strings.contains(line, "session_meta")
	case .Antigravity:
		return strings.contains(line, "\"MODEL\"") && strings.contains(line, "\"model\"")
	}
	return false
}

@(private = "file")
Claude_Seen :: struct {
	timestamp_secs: i64,
	model:          string,
	directory:      string,
	effort:         string,
	input:          u64,
	output:         u64,
	cache_creation: u64,
	cache_read:     u64,
	cache_5m:       u64,
	cache_1h:       u64,
}

@(private = "file")
Agy_Seen :: struct {
	timestamp_secs: i64,
	model:          string,
	input:          u64,
	output:         u64,
	cache_creation: u64,
	cache_read:     u64,
}

// Streams one JSONL file and invokes `emit` for every deduplicated usage event.
// Returns false only if stopped early or the file cannot be opened.
stream_scan_file :: proc(
	path: string,
	source: Source,
	stop: ^u32,
	ctx: rawptr,
	emit: proc(ctx: rawptr, ev: Stream_Event),
	out_quota: ^Codex_Quota,
	allocator: mem.Allocator,
	resume: ^Codex_Resume = nil,
) -> bool {
	cpath, cerr := strings.clone_to_cstring(path, allocator)
	if cerr != nil { return false }
	defer delete(cpath, allocator)

	fd := p.open(cpath, {.NOFOLLOW, .CLOEXEC})
	if fd < 0 { return false }
	defer p.close(fd)

	read_buf, rerr := make([]u8, STREAM_READ_CHUNK, allocator)
	if rerr != nil { return false }
	defer delete(read_buf, allocator)

	line_buf: [dynamic]u8
	line_buf.allocator = allocator
	defer delete(line_buf)

	scratch: [dynamic]u8
	scratch.allocator = allocator
	defer delete(scratch)

	// Per-file deduplication / cumulative state.
	claude_dedup: map[string]Claude_Seen
	claude_dedup.allocator = allocator
	defer {
		for k, v in claude_dedup {
			delete(k, allocator)
			delete(v.model, allocator)
			if len(v.directory) > 0 { delete(v.directory, allocator) }
			if len(v.effort) > 0 { delete(v.effort, allocator) }
		}
		delete(claude_dedup)
	}

	agy_dedup: map[i64]Agy_Seen
	agy_dedup.allocator = allocator
	defer {
		for _, v in agy_dedup {
			delete(v.model, allocator)
		}
		delete(agy_dedup)
	}

	codex_model := ""
	defer if len(codex_model) > 0 { delete(codex_model, allocator) }
	codex_dir := ""
	defer if len(codex_dir) > 0 { delete(codex_dir, allocator) }
	codex_effort := ""
	defer if len(codex_effort) > 0 { delete(codex_effort, allocator) }
	codex_has_prev := false
	codex_prev_total: [5]u64
	file_pos: i64 = 0
	consumed_offset: i64 = 0
	if source == .Codex && resume != nil && resume.valid && resume.offset > 0 {
		if p.lseek(fd, p.off_t(resume.offset), .SET) == p.off_t(resume.offset) {
			file_pos = resume.offset
			consumed_offset = resume.offset
			codex_has_prev = resume.has_prev
			codex_prev_total = resume.prev_total
			if resume.model_len > 0 {
				if s, err := strings.clone(string(resume.model_buf[:resume.model_len]), allocator); err == nil { codex_model = s }
			}
			if resume.dir_len > 0 {
				if s, err := strings.clone(string(resume.dir_buf[:resume.dir_len]), allocator); err == nil { codex_dir = s }
			}
			if resume.effort_len > 0 {
				if s, err := strings.clone(string(resume.effort_buf[:resume.effort_len]), allocator); err == nil { codex_effort = s }
			}
		}
	}

	process_line :: proc(
		line_bytes: []u8,
		source: Source,
		scratch: ^[dynamic]u8,
		claude_dedup: ^map[string]Claude_Seen,
		agy_dedup: ^map[i64]Agy_Seen,
		codex_model: ^string,
		codex_dir: ^string,
		codex_effort: ^string,
		codex_has_prev: ^bool,
		codex_prev_total: ^[5]u64,
		out_quota: ^Codex_Quota,
		ctx: rawptr,
		emit: proc(ctx: rawptr, ev: Stream_Event),
		allocator: mem.Allocator,
	) {
		n := len(line_bytes)
		for n > 0 && (line_bytes[n - 1] == '\r' || line_bytes[n - 1] == '\n') { n -= 1 }
		if n == 0 { return }
		line := string(line_bytes[:n])
		if !line_may_match(source, line) { return }

		need := n * 2 + 64
		if len(scratch^) < need {
			if resize(scratch, need) != nil { return }
		}

		switch source {
		case .Claude:
			row, disp := decode_claude(line, scratch^[:], 64)
			if disp != .Candidate || len(row.model) == 0 { return }
			if len(row.message) > 0 || len(row.request) > 0 {
				key_buf: [512]u8
				kl := 0
				if len(row.message) < 250 {
					copy(key_buf[kl:], row.message)
					kl += len(row.message)
				}
				key_buf[kl] = ':'
				kl += 1
				if len(row.request) < 250 {
					copy(key_buf[kl:], row.request)
					kl += len(row.request)
				}
				k := string(key_buf[:kl])
				if prev, exists := claude_dedup^[k]; exists {
					// Keep the entry with greater total tokens (final streaming chunk).
					prev_tot := prev.input + prev.output + prev.cache_creation + prev.cache_read
					cur_tot := row.input + row.output + row.cache_creation + row.cache_read
					if cur_tot >= prev_tot {
						if new_m, merr := strings.clone(row.model, allocator); merr == nil {
							delete(prev.model, allocator)
							if len(prev.directory) > 0 { delete(prev.directory, allocator) }
							if len(prev.effort) > 0 { delete(prev.effort, allocator) }
							nd, _ := strings.clone(row.directory, allocator) if row.has_directory else "", mem.Allocator_Error.None
							ne, _ := strings.clone(row.effort, allocator) if row.has_effort else "", mem.Allocator_Error.None
							claude_dedup^[k] = Claude_Seen{
								timestamp_secs = row.timestamp.secs,
								model          = new_m,
								directory      = nd,
								effort         = ne,
								input          = row.input,
								output         = row.output,
								cache_creation = row.cache_creation,
								cache_read     = row.cache_read,
								cache_5m       = row.cache_5m,
								cache_1h       = row.cache_1h,
							}
						}
					}
				} else {
					ck, kerr := strings.clone(k, allocator)
					cm, merr := strings.clone(row.model, allocator)
					if kerr == nil && merr == nil {
						nd, _ := strings.clone(row.directory, allocator) if row.has_directory else "", mem.Allocator_Error.None
						ne, _ := strings.clone(row.effort, allocator) if row.has_effort else "", mem.Allocator_Error.None
						claude_dedup^[ck] = Claude_Seen{
							timestamp_secs = row.timestamp.secs,
							model          = cm,
							directory      = nd,
							effort         = ne,
							input          = row.input,
							output         = row.output,
							cache_creation = row.cache_creation,
							cache_read     = row.cache_read,
							cache_5m       = row.cache_5m,
							cache_1h       = row.cache_1h,
						}
					} else {
						if kerr == nil { delete(ck, allocator) }
						if merr == nil { delete(cm, allocator) }
					}
				}
			} else {
				emit(ctx, Stream_Event{
					timestamp_secs = row.timestamp.secs,
					source         = .Claude,
					model          = row.model,
					directory      = row.directory if row.has_directory else "",
					effort         = row.effort if row.has_effort else "",
					input          = row.input,
					output         = row.output,
					cache_creation = row.cache_creation,
					cache_read     = row.cache_read,
					cache_5m       = row.cache_5m,
					cache_1h       = row.cache_1h,
				})
			}

		case .Codex:
			row := decode_codex(line, scratch^[:], 64)
			if row.kind == .Session {
				if row.has_directory && len(row.directory) > 0 {
					if cd, derr := strings.clone(row.directory, allocator); derr == nil {
						if len(codex_dir^) > 0 { delete(codex_dir^, allocator) }
						codex_dir^ = cd
					}
				}
				return
			}
			if row.kind == .Turn {
				if len(row.model) > 0 {
					if cm, merr := strings.clone(row.model, allocator); merr == nil {
						if len(codex_model^) > 0 { delete(codex_model^, allocator) }
						codex_model^ = cm
					}
				}
				if row.has_effort && len(row.effort) > 0 {
					if ce, eerr := strings.clone(row.effort, allocator); eerr == nil {
						if len(codex_effort^) > 0 { delete(codex_effort^, allocator) }
						codex_effort^ = ce
					}
				}
				return
			}
			if row.kind != .Usage { return }
			if out_quota != nil && (row.quota.weekly.present || row.quota.five_hour.present) {
				if !out_quota.weekly.present && !out_quota.five_hour.present || row.quota.at.secs >= out_quota.at.secs {
					out_quota^ = row.quota
				}
			}
			// Compute delta from cumulative totals (fallback to last_token_usage).
			cur := row.total
			has_tot := (cur[0] | cur[1] | cur[2] | cur[3] | cur[4]) != 0
			delta: [5]u64
			if has_tot {
				if codex_has_prev^ && cur[0] >= codex_prev_total^[0] && cur[1] >= codex_prev_total^[1] && cur[2] >= codex_prev_total^[2] && cur[3] >= codex_prev_total^[3] {
					for i in 0 ..< 5 {
						delta[i] = cur[i] - codex_prev_total^[i] if cur[i] >= codex_prev_total^[i] else 0
					}
				} else {
					delta = row.last
					if (delta[0] | delta[1] | delta[2] | delta[3]) == 0 && !codex_has_prev^ {
						delta = cur
					}
				}
				codex_prev_total^ = cur
				codex_has_prev^ = true
			} else {
				delta = row.last
			}
			// Codex token_count layout: [0]=input_tokens (includes cached), [1]=cached_input_tokens, [2]=output_tokens, [3]=reasoning_output_tokens
			cached := min(delta[1], delta[0])
			uncached_in := delta[0] - cached
			out_tok := delta[2] + delta[3]
			if uncached_in == 0 && cached == 0 && out_tok == 0 { return }
			m := codex_model^ if len(codex_model^) > 0 else "gpt-5"
			emit(ctx, Stream_Event{
				timestamp_secs = row.timestamp.secs,
				source         = .Codex,
				model          = m,
				directory      = codex_dir^,
				effort         = codex_effort^,
				input          = uncached_in,
				output         = out_tok,
				cache_read     = cached,
			})

		case .Antigravity:
			row, disp := decode_antigravity(line, scratch^[:], 64)
			if disp != .Candidate || len(row.model) == 0 { return }
			if prev, exists := agy_dedup^[row.step]; exists {
				delete(prev.model, allocator)
			}
			if cm, merr := strings.clone(row.model, allocator); merr == nil {
				agy_dedup^[row.step] = Agy_Seen{
					timestamp_secs = row.timestamp.secs,
					model          = cm,
					input          = row.input,
					output         = row.output,
					cache_creation = row.cache_creation,
					cache_read     = row.cache_read,
				}
			}
		}
	}

	skipping := false
	for {
		if stream_stopped(stop) { return false }
		n := p.read(fd, raw_data(read_buf), len(read_buf))
		if n < 0 {
			if p.get_errno() == .EINTR { continue }
			return false
		}
		if n == 0 { break }
		chunk := read_buf[:int(n)]
		pos := 0
		for pos < len(chunk) {
			nl := -1
			for j in pos ..< len(chunk) {
				if chunk[j] == '\n' { nl = j; break }
			}
			if nl >= 0 {
				if !skipping {
					seg := chunk[pos:nl]
					if len(line_buf) == 0 {
						if len(seg) <= STREAM_MAX_LINE {
							process_line(seg, source, &scratch, &claude_dedup, &agy_dedup, &codex_model, &codex_dir, &codex_effort, &codex_has_prev, &codex_prev_total, out_quota, ctx, emit, allocator)
						}
					} else {
						if len(line_buf) + len(seg) <= STREAM_MAX_LINE {
							append(&line_buf, ..seg)
							process_line(line_buf[:], source, &scratch, &claude_dedup, &agy_dedup, &codex_model, &codex_dir, &codex_effort, &codex_has_prev, &codex_prev_total, out_quota, ctx, emit, allocator)
						}
						clear(&line_buf)
					}
				} else {
					skipping = false
					clear(&line_buf)
				}
				pos = nl + 1
				consumed_offset = file_pos + i64(pos)
			} else {
				if !skipping {
					seg := chunk[pos:]
					if len(line_buf) + len(seg) > STREAM_MAX_LINE {
						skipping = true
						clear(&line_buf)
					} else {
						append(&line_buf, ..seg)
					}
				}
				break
			}
		}
		file_pos += i64(n)
	}
	if !skipping && len(line_buf) > 0 && len(line_buf) <= STREAM_MAX_LINE {
		process_line(line_buf[:], source, &scratch, &claude_dedup, &agy_dedup, &codex_model, &codex_dir, &codex_effort, &codex_has_prev, &codex_prev_total, out_quota, ctx, emit, allocator)
	}
	if source == .Codex && resume != nil {
		resume.valid = true
		resume.offset = consumed_offset
		resume.has_prev = codex_has_prev
		resume.prev_total = codex_prev_total
		ml := min(len(codex_model), len(resume.model_buf))
		if ml > 0 { copy(resume.model_buf[:ml], codex_model[:ml]) }
		resume.model_len = u8(ml)
		dl := min(len(codex_dir), len(resume.dir_buf))
		if dl > 0 { copy(resume.dir_buf[:dl], codex_dir[:dl]) }
		resume.dir_len = u16(dl)
		el := min(len(codex_effort), len(resume.effort_buf))
		if el > 0 { copy(resume.effort_buf[:el], codex_effort[:el]) }
		resume.effort_len = u8(el)
	}

	// Flush deduplicated Claude & Antigravity records.
	for _, v in claude_dedup {
		emit(ctx, Stream_Event{
			timestamp_secs = v.timestamp_secs,
			source         = .Claude,
			model          = v.model,
			directory      = v.directory,
			effort         = v.effort,
			input          = v.input,
			output         = v.output,
			cache_creation = v.cache_creation,
			cache_read     = v.cache_read,
			cache_5m       = v.cache_5m,
			cache_1h       = v.cache_1h,
		})
	}
	for _, v in agy_dedup {
		emit(ctx, Stream_Event{
			timestamp_secs = v.timestamp_secs,
			source         = .Antigravity,
			model          = v.model,
			input          = v.input,
			output         = v.output,
			cache_creation = v.cache_creation,
			cache_read     = v.cache_read,
		})
	}
	return true
}
