package onboarding_test

// Shared fixtures. Every file is synthetic and lives under the directory
// passed as ONBOARDING_ROOT (Raven run storage). Nothing here reads a real
// home directory, real usage logs or credentials, and nothing is deleted:
// the runner owns scratch lifecycle.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import p "core:sys/posix"
import gauge "../../odin/gauge_app"
import onb "../../odin/gauge_app/onboarding"

ROOT :: #config(ONBOARDING_ROOT, "")

foreign import libc "system:c"

@(default_calling_convention = "c")
foreign libc {
	realpath :: proc(path: cstring, resolved: [^]u8) -> cstring ---
}

// Menu positions (see resolve.odin).
CONSENT_CONTINUE :: 0
CONSENT_CANCEL :: 1
PROV_CLAUDE :: 0
PROV_CODEX :: 1
PROV_AGY :: 2
PROV_CANCEL :: 3
ADD_ANOTHER :: 0
ADD_CONTINUE :: 1
ADD_BACK :: 2
ADD_CANCEL :: 3
LIM_CHOOSE :: 0
LIM_SKIP :: 1
LIM_BACK :: 2
LIM_CANCEL :: 3
REV_SAVE :: 0
REV_BACK :: 1
REV_START_OVER :: 2
REV_CANCEL :: 3
DMG_RETRY :: 0
DMG_FRESH :: 1
DMG_CANCEL :: 2

@(private)
case_counter: int

Test_Env :: struct {
	support: string,
	fault:   onb.Step,
	armed:   bool,
	hits:    int,
}

Fixture :: struct {
	dir:       string, // case directory
	support:   string, // <home>/Library/Application Support
	state_dir: string, // <support>/Gauge
	te:        ^Test_Env,
}

real_path :: proc(path: string) -> string {
	buf: [4096]u8
	c := strings.clone_to_cstring(path, context.temp_allocator)
	r := realpath(c, raw_data(buf[:]))
	if r == nil { return "" }
	return strings.clone(string(r), context.temp_allocator)
}

fixture :: proc(t: ^testing.T) -> Fixture {
	if ROOT == "" {
		testing.fail_now(t, "ONBOARDING_ROOT must name a Raven run directory")
	}
	base := real_path(ROOT)
	if base == "" { testing.fail_now(t, "ONBOARDING_ROOT does not exist") }
	case_counter += 1
	dir := fmt.tprintf("%s/case-%d-%d", base, int(p.getpid()), case_counter)
	support := fmt.tprintf("%s/home/Library/Application Support", dir)
	testing.expect(t, mkdirs(support))
	te := new(Test_Env, context.temp_allocator)
	te.support = support
	return Fixture{dir = dir, support = support, state_dir = fmt.tprintf("%s/Gauge", support), te = te}
}

support_cb :: proc(ctx: rawptr, a: mem.Allocator) -> (string, bool) {
	te := (^Test_Env)(ctx)
	s, err := strings.clone(te.support, a)
	return s, err == nil
}

fault_cb :: proc(ctx: rawptr, step: onb.Step) -> bool {
	te := (^Test_Env)(ctx)
	if te.armed && te.fault == step {
		te.hits += 1
		return true
	}
	return false
}

env_of :: proc(f: Fixture) -> onb.Env {
	return onb.Env{ctx = f.te, app_support = support_cb, fault = fault_cb}
}

// ---- scripted dialogs ----------------------------------------------------------------

Reply :: struct {
	path:   string,
	status: onb.Pick_Status,
}

Script :: struct {
	choices:        []int,
	files:          []Reply,
	ci, fi:         int,
	choose_calls:   int,
	open_calls:     int,
	bad_options:    bool, // a menu had fewer than 2 or more than 4 options
	missing_cancel: bool,
	exhausted:      bool,
	repeat_last:    bool, // keep answering with the final scripted reply
	bogus_index:    int, // when nonzero, return this index instead
}

choose_cb :: proc(ctx: rawptr, title: string, body: string, options: []string) -> (int, bool) {
	s := (^Script)(ctx)
	s.choose_calls += 1
	if len(options) < 2 || len(options) > 4 { s.bad_options = true }
	cancel := false
	for o in options {
		if o == "Cancel" { cancel = true }
	}
	if !cancel { s.missing_cancel = true }
	if s.bogus_index != 0 { return s.bogus_index, true }
	if s.ci >= len(s.choices) {
		if s.repeat_last && len(s.choices) > 0 { return s.choices[len(s.choices) - 1], true }
		s.exhausted = true
		return 0, false
	}
	c := s.choices[s.ci]
	s.ci += 1
	return c, true
}

file_cb :: proc(ctx: rawptr, title: string) -> (string, onb.Pick_Status) {
	s := (^Script)(ctx)
	s.open_calls += 1
	if s.fi >= len(s.files) {
		if s.repeat_last && len(s.files) > 0 {
			r := s.files[len(s.files) - 1]
			return r.path, r.status
		}
		s.exhausted = true
		return "", .Failed
	}
	r := s.files[s.fi]
	s.fi += 1
	return r.path, r.status
}

dialogs_of :: proc(s: ^Script) -> onb.Dialogs {
	return onb.Dialogs{ctx = s, choose = choose_cb, open_file = file_cb}
}

no_dialogs :: proc() -> onb.Dialogs {
	return {}
}

picked :: proc(path: string) -> Reply {
	return Reply{path = path, status = .Picked}
}

// ---- files -----------------------------------------------------------------------------

write_file :: proc(path: string, data: []u8) -> bool {
	c := strings.clone_to_cstring(path, context.temp_allocator)
	fd := p.open(c, {.WRONLY, .CREAT, .TRUNC}, p.mode_t{.IRUSR, .IWUSR})
	if fd < 0 { return false }
	defer p.close(fd)
	if len(data) == 0 { return true }
	return p.write(fd, raw_data(data), uint(len(data))) == len(data)
}

// Replace through a new inode, as an external editor would.
replace_file :: proc(path: string, data: []u8) -> bool {
	tmp := fmt.tprintf("%s.replacement", path)
	if !write_file(tmp, data) { return false }
	return p.rename(strings.clone_to_cstring(tmp, context.temp_allocator), strings.clone_to_cstring(path, context.temp_allocator)) == 0
}

read_file :: proc(path: string) -> ([]u8, bool) {
	data, err := os.read_entire_file(path, context.temp_allocator)
	return data, err == nil
}

exists :: proc(path: string) -> bool {
	st: p.stat_t
	return p.lstat(strings.clone_to_cstring(path, context.temp_allocator), &st) == .OK
}

mode_of :: proc(path: string) -> p.mode_t {
	st: p.stat_t
	if p.lstat(strings.clone_to_cstring(path, context.temp_allocator), &st) != .OK { return {} }
	return st.st_mode
}

// Create a synthetic usage log (content is never interpreted by onboarding).
make_log :: proc(t: ^testing.T, f: Fixture, name: string) -> string {
	dir := fmt.tprintf("%s/logs", f.dir)
	testing.expect(t, mkdirs(dir))
	path := fmt.tprintf("%s/%s", dir, name)
	testing.expect(t, write_file(path, bytes("{}\n")))
	return path
}

make_agy :: proc(t: ^testing.T, f: Fixture, uuid: string, file: string) -> string {
	dir := fmt.tprintf("%s/agy/brain/%s/.system_generated/logs", f.dir, uuid)
	testing.expect(t, mkdirs(dir))
	path := fmt.tprintf("%s/%s", dir, file)
	testing.expect(t, write_file(path, bytes("{}\n")))
	return path
}

// Create a directory tree; an already existing directory is fine.
mkdirs :: proc(path: string) -> bool {
	err := os.make_directory_all(path)
	return err == nil || err == .Exist
}

bytes :: proc(s: string) -> []u8 {
	return transmute([]u8)s
}

cstr :: proc(s: string) -> cstring {
	return strings.clone_to_cstring(s, context.temp_allocator)
}

fmt_path :: proc(f: Fixture, rel: string) -> string {
	return fmt.tprintf("%s/%s", f.dir, rel)
}

in_state :: proc(f: Fixture, name: string) -> string {
	return fmt.tprintf("%s/%s", f.state_dir, name)
}

state_file :: proc(f: Fixture) -> string {
	return fmt.tprintf("%s/selection-v1", f.state_dir)
}

// Names inside a directory, excluding . and ..
list_dir :: proc(path: string) -> [dynamic]string {
	names := make([dynamic]string, 0, 4, context.temp_allocator)
	dir := p.opendir(strings.clone_to_cstring(path, context.temp_allocator))
	if dir == nil { return names }
	defer p.closedir(dir)
	for {
		ent := p.readdir(dir)
		if ent == nil { break }
		name := strings.clone_from_cstring(cstring(raw_data(ent.d_name[:])), context.temp_allocator)
		if name == "." || name == ".." { continue }
		append(&names, name)
	}
	return names
}

// Only the lease file and the record may ever live in the state directory.
only_managed_entries :: proc(f: Fixture) -> bool {
	for n in list_dir(f.state_dir) {
		if n != "gauge.lock" && n != "selection-v1" { return false }
	}
	return true
}

same_config :: proc(a, b: gauge.Config) -> bool {
	if a.launch_mode != b.launch_mode || a.state_dir != b.state_dir || a.rate_limits != b.rate_limits { return false }
	if a.has_budget != b.has_budget || a.budget_cents != b.budget_cents || a.refresh_secs != b.refresh_secs { return false }
	if len(a.files) != len(b.files) { return false }
	for x, i in a.files {
		y := b.files[i]
		if x.path != y.path || x.source != y.source || x.conversation != y.conversation { return false }
	}
	return true
}

// Drive one automatic launch.
launch :: proc(f: Fixture, s: ^Script, a := context.allocator) -> onb.Result {
	return onb.resolve(nil, a, dialogs_of(s), env_of(f))
}

// Full first-launch script for one Claude log and no rate limits file.
claude_only :: proc(log: string) -> Script {
	choices := make([]int, 5, context.temp_allocator)
	choices[0], choices[1], choices[2], choices[3], choices[4] = CONSENT_CONTINUE, PROV_CLAUDE, ADD_CONTINUE, LIM_SKIP, REV_SAVE
	files := make([]Reply, 1, context.temp_allocator)
	files[0] = picked(log)
	return Script{choices = choices, files = files}
}

// ---- failing allocator ------------------------------------------------------------------

Fail_Alloc :: struct {
	backing:   mem.Allocator,
	remaining: int,
	failed:    bool,
}

fail_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	fa := (^Fail_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if fa.remaining <= 0 {
			fa.failed = true
			return nil, .Out_Of_Memory
		}
		fa.remaining -= 1
	}
	return fa.backing.procedure(fa.backing.data, mode, size, alignment, old_memory, old_size, loc)
}
