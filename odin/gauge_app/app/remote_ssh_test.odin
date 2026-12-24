#+test
#+build darwin
package main

import "core:testing"

@(private = "file")
parsed :: proc(text: string, skipped: ^int = nil) -> [dynamic]Remote_Machine {
	return parse_remote_machines(transmute([]u8)text, context.allocator, skipped)
}

@(private = "file")
release :: proc(list: [dynamic]Remote_Machine) {
	machines := list
	for &m in machines { remote_machine_destroy(&m, context.allocator) }
	delete(machines)
}

@(test)
remote_parse_compact_and_rust_shapes :: proc(t: ^testing.T) {
	compact := parsed(`[{"id":"box","host":"me@box"}]`)
	defer release(compact)
	if testing.expect_value(t, len(compact), 1) {
		testing.expect_value(t, compact[0].name, "box")
		testing.expect_value(t, compact[0].claude_dir, "~/.claude/projects")
	}
	rust := parsed(`{"machines":[{"id":"gpu","displayName":"GPU host","ssh":{"host":"gpu","user":"u","port":2222}},{"id":"here","kind":"local"}]}`)
	defer release(rust)
	if testing.expect_value(t, len(rust), 1) {
		testing.expect_value(t, rust[0].host, "u@gpu")
		testing.expect_value(t, rust[0].port, 2222)
		testing.expect_value(t, rust[0].name, "GPU host")
	}
}

@(test)
remote_parse_rejects_unsafe_and_unsupported :: proc(t: ^testing.T) {
	skipped := 0
	list := parsed(`[
		{"id":"../x","host":"h"},
		{"id":"local","host":"h"},
		{"id":"a","host":"-oProxyCommand=x"},
		{"id":"b","host":"h","claude_dir":"~/x;rm"},
		{"id":"c","host":"h","ssh":{"identityFile":"k"}},
		{"id":"d","host":"h","includeDefaultClaudeDir":false},
		{"id":"ok","host":"h","name":"local"},
		{"id":"ok","host":"other"}
	]`, &skipped)
	defer release(list)
	testing.expect_value(t, skipped, 2)
	if testing.expect_value(t, len(list), 1) {
		testing.expect_value(t, list[0].id, "ok")
		testing.expect_value(t, list[0].name, "ok")
		testing.expect_value(t, list[0].host, "h")
	}
}

@(test)
remote_classify_table :: proc(t: ^testing.T) {
	ok := Sync_Exit{end = .Exited, code = 0}
	missing := Sync_Exit{end = .Exited, code = RSYNC_MISSING_SOURCE}
	ssh := Sync_Exit{end = .Exited, code = 255}
	slow := Sync_Exit{end = .Timed_Out}
	bad := Sync_Exit{end = .Exited, code = 1}
	testing.expect_value(t, classify_sync(ok, ok), Remote_State.Ok)
	testing.expect_value(t, classify_sync(ok, missing), Remote_State.Ok)
	testing.expect_value(t, classify_sync(bad, ok), Remote_State.Partial)
	testing.expect_value(t, classify_sync(ssh, ssh), Remote_State.Unreachable)
	testing.expect_value(t, classify_sync(slow, bad), Remote_State.Unreachable)
	testing.expect_value(t, classify_sync(bad, missing), Remote_State.Failed)
}

@(test)
remote_note_is_empty_when_all_ok :: proc(t: ^testing.T) {
	reports: Remote_Reports
	reports.count = 1
	reports.items[0].state = .Ok
	reports.items[0].last_ok = 100
	buf: [REMOTE_NOTE_BYTES]u8
	testing.expect_value(t, remote_status_note(buf[:], &reports, 200), "")
	testing.expect(t, !remote_note_ages(&reports))
	reports.items[0].state = .Unreachable
	testing.expect(t, remote_status_note(buf[:], &reports, 200) != "")
	testing.expect(t, remote_note_ages(&reports))
}

@(test)
remote_request_after_shutdown_is_refused :: proc(t: ^testing.T) {
	rw: Remote_Worker
	remote_worker_init(&rw, "/nonexistent", "/nonexistent", context.allocator)
	remote_worker_signal(&rw)
	testing.expect(t, !remote_worker_request(&rw))
	remote_worker_destroy(&rw)
	remote_worker_destroy(&rw)
}
