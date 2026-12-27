package tray_model

import "core:math"

@(private)
chart_remaining :: proc(inp: ^Input, chart: int) -> OptF64 {
	pk: ProviderKey
	which := 0 // 0 five hour, 1 weekly, 2 credit
	switch chart {
	case 1:
		pk, which = .Claude, 0
	case 2:
		pk, which = .Claude, 1
	case 3:
		pk, which = .Codex, 0
	case 4:
		pk, which = .Codex, 1
	case 5:
		pk, which = .Gemini, 0
	case 6:
		pk, which = .Gemini, 1
	case 7:
		pk, which = .Kiro, 2
	case 8:
		pk, which = .Muse, 0
	case 9:
		pk, which = .Muse, 1
	case 10: pk, which = .Claude, 2
	case 11: pk, which = .Codex, 2
	case:
		return OptF64{}
	}
	prov, found := find_provider(inp, pk)
	if !found {
		return OptF64{}
	}
	rem: OptF64
	switch which {
	case 0:
		if prov.five_hour.present {
			rem = norm_opt(prov.five_hour.remaining)
		}
	case 1:
		if prov.weekly.present {
			rem = norm_opt(prov.weekly.remaining)
		}
	case:
		if prov.credits.present && prov.credits.enabled {
			used := norm_opt(prov.credits.used)
			if used.present {rem = OptF64{true, clamp_f64(100 - used.value, 0, 100)}}
		}
	}
	return rem
}

@(private)
percent_value :: proc(o: OptF64) -> u64 {
	return u64(math.round(clamp_f64(o.value, 0, 100)))
}
