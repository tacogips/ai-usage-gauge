#+build darwin
#+test
package main

import "core:os"
import "core:testing"

read_calls: int

@(test)
interrupted_trace_is_retried_before_replay :: proc(t: ^testing.T) {
	injected :: proc(path: string) -> ([]u8, os.Error) {
		read_calls += 1
		if path == "missing" { return nil, os.Platform_Error.ENOENT }
		if path == "eventual" && read_calls == 2 { return nil, nil }
		return nil, os.Platform_Error.EINTR
	}
	read_calls = 0
	_, ok := read_trace("eventual", injected)
	testing.expect(t, ok == nil && read_calls == 2)
	read_calls = 0
	_, missing := read_trace("missing", injected)
	testing.expect(t, missing == os.Platform_Error.ENOENT && read_calls == 1)
	read_calls = 0
	_, interrupted := read_trace("busy", injected)
	testing.expect(t, interrupted == os.Platform_Error.EINTR && read_calls == 4)
}
