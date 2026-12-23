package main

// Replays limits.qnt traces through the production quota transitions. Only
// action inputs drive the implementation; every modeled observable is then
// compared.

import gauge ".."
import src "../../usage_sources"
import q "../../../vendor/raven/quint-odin"
import "core:fmt"
import "core:os"

State :: struct {
	now: i64,
	cache_at: i64,
	rows: [dynamic]i64,
	published: gauge.Limits,
	winner: i64,
}

Action :: enum {
	Init,
	Log,
	Cache,
	Invalidate,
	Tick,
	Refuse,
	Publish,
}

// Trace labels, shared by registration, decoding and diagnostics.
@(rodata)
action_labels := [Action]string {
	.Init       = "init",
	.Log        = "log",
	.Cache      = "cache",
	.Invalidate = "invalidate",
	.Tick       = "tick",
	.Refuse     = "refuse",
	.Publish    = "publish",
}

// Coverage across all traces. A decoded row's strings die with q.replay, so
// nothing borrowed from a row is kept.
covered: [Action]bool

decode_action :: proc(label: string) -> (Action, bool) {
	for name, action in action_labels {
		if name == label {return action, true}
	}
	return .Init, false
}

// The cache reports 10% used and the log 20%, so the winner is observable.
cache_document :: proc(at: i64) -> string {
	return fmt.tprintf(`{{"codex":{{"observedAt":"1970-01-01T00:%02d:%02dZ","windows":[{{"kind":"weekly","usedPercent":10}}]}}}}`, at/60, at%60)
}

publish :: proc(s: ^State) -> bool {
	now := src.Instant{secs = s.now}
	staged: gauge.Limits
	if s.cache_at >= 0 {
		doc := cache_document(s.cache_at)
		if !gauge.decode_limit_cache(transmute([]u8)doc, now, &staged, context.allocator) {return false}
		staged.present = true
	}
	log: src.Codex_Quota
	for t in s.rows {
		if src.quota_admissible(t, s.now) {
			src.keep_latest_quota(&log, {at = {secs = t}, weekly = {present = true, used = 20}})
		}
	}
	took_log := gauge.merge_limit_log(&staged, log, now)
	codex := staged.providers[1]
	s.winner = 2 if took_log else 1 if codex.weekly.present else 0
	s.published = staged
	return true
}

act :: proc(s: ^State, row: q.Row) -> bool {
	arg, ok := q.integer(row["arg"])
	op, named := row["op"].(string)
	if !ok || !named {return false}
	action, known := decode_action(op)
	if !known {return false}
	covered[action] = true
	switch action {
	case .Init:
		clear(&s.rows)
		s^ = {now = 100, cache_at = -1, rows = s.rows}
	case .Log: if append(&s.rows, arg) != 1 {return false}
	case .Cache: s.cache_at = arg
	case .Invalidate:
		clear(&s.rows)
		s.cache_at = -1
	case .Tick: s.now += arg
	case .Refuse:
		before := s.published
		bad := "{"
		if gauge.decode_limit_cache(transmute([]u8)bad, {secs = s.now}, &s.published, context.allocator) {return false}
		if s.published != before {return false}
	case .Publish: return publish(s)
	}
	return true
}

matches :: proc(s: ^State, row: q.Row) -> bool {
	now, a := q.integer(row["now"])
	cache_at, b := q.integer(row["cacheAt"])
	winner, c := q.integer(row["winner"])
	at, d := q.integer(row["at"])
	stale, e := row["stale"].(bool)
	if !a || !b || !c || !d || !e || now != s.now || cache_at != s.cache_at {return false}
	codex := s.published.providers[1]
	if winner != s.winner {
		logged := false
		for t in s.rows {logged = logged || t == cache_at}
		kind := "at equal second" if logged else "at different seconds"
		fmt.eprintfln("limits replay: winner mismatch %s: model %d, production %d", kind, winner, s.winner)
		return false
	}
	got_at := s.published.codex_at if s.winner != 0 else -1
	used := 20.0 if winner == 2 else 10.0 if winner == 1 else 0.0
	return at == got_at && stale == (codex.status == .Stale) && codex.weekly.used == used &&
		(codex.status == .Unavailable) == (winner == 0)
}

main :: proc() {
	if len(os.args) < 2 {os.exit(2)}
	model := q.Model(State){selector = "op", matches = matches}
	model.actions = make(type_of(model.actions))
	defer delete(model.actions)
	for label in action_labels {model.actions[label] = act}
	for file in os.args[1:] {
		s: State
		defer delete(s.rows)
		if !q.replay(model, &s, file) {os.exit(1)}
	}
	// Empty or truncated coverage is a failure.
	for label, action in action_labels {
		if !covered[action] {
			fmt.eprintln("limits replay: no coverage of", label)
			os.exit(1)
		}
	}
	fmt.println("Replayed", len(os.args)-1, "limits traces")
}
