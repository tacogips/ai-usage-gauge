package main

// Replays traces from odin/gauge_app/quota.qnt.

import gauge ".."
import src "../../usage_sources"
import q "../../../vendor/raven/quint-odin"
import "core:fmt"
import "core:os"

State :: struct {
	cache: i64,
	log: src.Codex_Quota,
}

act :: proc(s: ^State, row: q.Row) -> bool {
	t,ok := q.integer(row["stamp"])
	if !ok || t < -1 {return false}
	op,_ := row["op"].(string)
	switch op {
	case "init": s^ = {cache=-1}
	case "cache": s.cache = t
	case "log":
		if t >= 0 {src.keep_latest_quota(&s.log,{at={secs=t},weekly={present=true}})}
	case "clear": s.log = {}
	case: return false
	}
	return true
}

matches :: proc(s: ^State, row: q.Row) -> bool {
	c,a := q.integer(row["cached"])
	l,b := q.integer(row["logged"])
	w,d := q.integer(row["winner"])
	logged := src.quota_present(s.log)
	t := s.log.at.secs if logged else i64(-1)
	got := gauge.quota_pick(100,s.cache >= 0,s.cache,logged,t)
	return a && b && d && c == s.cache && l == t && w == i64(got)
}

main :: proc() {
	if len(os.args) < 2 {os.exit(2)}
	model := q.Model(State){selector="op",matches=matches}
	model.actions = make(type_of(model.actions))
	defer delete(model.actions)
	for op in ([4]string{"init","cache","log","clear"}) {model.actions[op] = act}
	for file in os.args[1:] {
		s: State
		if !q.replay(model,&s,file) {os.exit(1)}
	}
	fmt.println("Replayed",len(os.args)-1,"traces")
}
