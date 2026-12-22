package onboarding

// Per-refresh gate for automatic sessions. The selection was validated when it
// was chosen or loaded; files can change afterwards. Before every scan the
// host asks again, with the same metadata-only rules, whether the enabled
// selected logs and the approved limits file are still the regular, unique,
// non-aliased files that were authorized. Nothing is opened or read here.

import "core:mem"
import gauge ".."
import S "../../usage_sources"

@(private)
provider_of :: proc(src: S.Source) -> Provider {
	switch src {
	case .Claude: return .Claude
	case .Codex: return .Codex
	case .Antigravity: return .Antigravity
	}
	return Provider(0)
}

// .None also when no file is enabled for the mask: nothing will be read.
recheck_config :: proc(s: ^Session, cfg: ^gauge.Config, enabled_mask: u32, a: mem.Allocator) -> File_Error {
	entries, merr := make([dynamic]Entry, 0, len(cfg.files), a)
	if merr != nil { return .Allocation }
	defer delete(entries)
	for f in cfg.files {
		if !gauge.source_enabled(enabled_mask, f.source) { continue }
		if _, aerr := append(&entries, Entry{provider = provider_of(f.source), path = f.path}); aerr != nil {
			return .Allocation
		}
	}
	if len(entries) == 0 { return .None }
	limits := ""
	if cfg.limits_explicit {
		// The limits file is optional: a vanished one means "no limits",
		// anything else wrong with it fails closed.
		switch err := recheck_limits(s, cfg.rate_limits, a); err {
		case .None: limits = cfg.rate_limits
		case .Missing:
		case .Syntax, .Unsafe, .Excluded, .Duplicate, .Conversation, .Count, .IO, .Allocation: return err
		}
	}
	anchor := s.anchor
	return validate_selection(Selection{entries = entries[:], limits = limits}, &anchor, a)
}

// The approved limits file alone, for the read that follows a scan.
recheck_limits :: proc(s: ^Session, path: string, a: mem.Allocator) -> File_Error {
	if path_canonical(path, a) != .Ok { return .Syntax }
	anchor := s.anchor
	id, err := check_regular_file(path, &anchor)
	if err != .None { return err }
	if id == anchor.lock || id == anchor.state { return .Excluded }
	return .None
}
