#+test
#+build darwin
package resident_app

// Admission bounds. Pure validation before any native work.

import "base:runtime"
import "core:testing"
import tm "../tray_model"
import uw "../usage_windows"

@(private = "file")
loading :: proc() -> Snapshot {
	return Snapshot{revision = 1, content = .Loading, tray = tm.Input{default_refresh = 60, cycle = uw.Cycle{kind = .Daily}}}
}

@(test)
admit_accepts_bounds :: proc(t: ^testing.T) {
	s := loading()
	s.reason = string(make([]u8, 160, context.temp_allocator))
	// 160 bytes of NUL is not single-line text, but admission only bounds it: the
	// scene substitutes its default message.
	testing.expect_value(t, admit(&s, context.allocator), Error.None)
	providers := make([]tm.Provider, MAX_PROVIDERS, context.temp_allocator)
	s.tray.providers = providers
	testing.expect_value(t, admit(&s, context.allocator), Error.None)
}

@(test)
admit_rejects_out_of_bounds :: proc(t: ^testing.T) {
	testing.expect_value(t, admit(nil, context.allocator), Error.Revision)

	s := loading()
	s.revision = 0
	testing.expect_value(t, admit(&s, context.allocator), Error.Revision)

	s = loading()
	s.reason = string(make([]u8, 161, context.temp_allocator))
	testing.expect_value(t, admit(&s, context.allocator), Error.Invalid_Snapshot)

	s = loading()
	s.content = Content(7)
	testing.expect_value(t, admit(&s, context.allocator), Error.Invalid_Snapshot)

	s = loading()
	s.tray.providers = make([]tm.Provider, MAX_PROVIDERS + 1, context.temp_allocator)
	testing.expect_value(t, admit(&s, context.allocator), Error.Invalid_Snapshot)

	s = loading()
	s.tray.commands = make([]tm.CommandReport, MAX_COMMANDS + 1, context.temp_allocator)
	testing.expect_value(t, admit(&s, context.allocator), Error.Invalid_Snapshot)

	// Nonzero length with nil data and negative length are refused before indexing.
	s = loading()
	nil_data := runtime.Raw_Slice{data = nil, len = 1}
	s.tray.providers = transmute([]tm.Provider)nil_data
	testing.expect_value(t, admit(&s, context.allocator), Error.Invalid_Snapshot)

	s = loading()
	negative := runtime.Raw_Slice{data = nil, len = -1}
	s.tray.providers = transmute([]tm.Provider)negative
	testing.expect_value(t, admit(&s, context.allocator), Error.Invalid_Snapshot)

	// Ready needs exactly 30 table days.
	s = loading()
	s.content = .Ready
	testing.expect_value(t, admit(&s, context.allocator), Error.Invalid_Snapshot)
}

@(test)
admit_error_string_bound :: proc(t: ^testing.T) {
	s := loading()
	s.tray.error = uw.OptString{present = true, value = string(make([]u8, MAX_ERROR_BYTES, context.temp_allocator))}
	testing.expect_value(t, admit(&s, context.allocator), Error.None)
	s.tray.error = uw.OptString{present = true, value = string(make([]u8, MAX_ERROR_BYTES + 1, context.temp_allocator))}
	testing.expect_value(t, admit(&s, context.allocator), Error.Invalid_Snapshot)
}
