package main

// Replays Quint ITF traces of onboarding.qnt through the production
// transition model_apply (and thereby commit_verdict), comparing every
// modelled observable after init and after each step.

import onb ".."
import q "../../../../vendor/raven/quint-odin"
import "core:fmt"
import "core:os"

LIMIT :: u32(2)

int_of :: proc(row: q.Row, key: string) -> (int, bool) {
	n, ok := q.integer(row[key])
	return int(n), ok
}

step :: proc(m: ^onb.Model, row: q.Row, act: onb.Action) -> bool {
	who, ok1 := int_of(row, "who")
	arg, ok2 := int_of(row, "arg")
	if !ok1 || !ok2 || who < 0 || who > 2 || arg < 0 || arg > 2 { return false }
	onb.model_apply(m, act, who, u8(arg), LIMIT)
	return true
}

act_init :: proc(m: ^onb.Model, row: q.Row) -> bool { return step(m, row, .Init) }
act_acquire :: proc(m: ^onb.Model, row: q.Row) -> bool { return step(m, row, .Acquire) }
act_release :: proc(m: ^onb.Model, row: q.Row) -> bool { return step(m, row, .Release) }
act_edit :: proc(m: ^onb.Model, row: q.Row) -> bool { return step(m, row, .Edit) }
act_approve :: proc(m: ^onb.Model, row: q.Row) -> bool { return step(m, row, .Approve) }
act_cancel :: proc(m: ^onb.Model, row: q.Row) -> bool { return step(m, row, .Cancel) }
act_commit :: proc(m: ^onb.Model, row: q.Row) -> bool { return step(m, row, .Commit) }
act_crash :: proc(m: ^onb.Model, row: q.Row) -> bool { return step(m, row, .Fail) }
act_external :: proc(m: ^onb.Model, row: q.Row) -> bool { return step(m, row, .External) }

outcome_name :: proc(o: onb.Outcome) -> string {
	switch o {
	case .None: return "none"
	case .Committed: return "committed"
	case .Stale: return "stale"
	case .Denied: return "denied"
	case .Overflow: return "overflow"
	case .Failed: return "failed"
	}
	return ""
}

matches :: proc(m: ^onb.Model, row: q.Row) -> bool {
	published, a := int_of(row, "published")
	rev, b := int_of(row, "rev")
	holder, c := int_of(row, "holder")
	d1, d := int_of(row, "d1")
	d2, e := int_of(row, "d2")
	b1, f := int_of(row, "b1")
	b2, g := int_of(row, "b2")
	ap1, h := row["ap1"].(bool)
	ap2, i := row["ap2"].(bool)
	last, j := row["last"].(string)
	if !(a && b && c && d && e && f && g && h && i && j) { return false }
	return published == int(m.published) && rev == int(m.revision) && holder == int(m.holder) &&
		d1 == int(m.draft[0]) && d2 == int(m.draft[1]) &&
		b1 == int(m.base[0]) && b2 == int(m.base[1]) &&
		ap1 == m.approved[0] && ap2 == m.approved[1] && last == outcome_name(m.last)
}

main :: proc() {
	if len(os.args) < 2 { os.exit(2) }
	model := q.Model(onb.Model){selector = "op", matches = matches}
	model.actions = make(type_of(model.actions))
	defer delete(model.actions)
	model.actions["init"] = act_init
	model.actions["acquire"] = act_acquire
	model.actions["release"] = act_release
	model.actions["edit"] = act_edit
	model.actions["approve"] = act_approve
	model.actions["cancel"] = act_cancel
	model.actions["commit"] = act_commit
	model.actions["crash"] = act_crash
	model.actions["external"] = act_external
	for file in os.args[1:] {
		s: onb.Model
		if !q.replay(model, &s, file) { os.exit(1) }
	}
	fmt.println("Replayed", len(os.args) - 1, "traces")
}
